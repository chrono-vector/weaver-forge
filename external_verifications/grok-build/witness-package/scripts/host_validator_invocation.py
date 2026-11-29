"""Lane-local Windows Host invocation. Live path consumes framed-json-full-v1.

framed-json-v1 remains available from the validator and from consume_stdout_v1.
This module is not Contract output.

Trusted package/interpreter/Host, non-adversarial same-user filesystem. No sandbox
or signature claim. Live Host never enables test_script. The tested envelope is
CPython 3.14 / Windows 11; other platforms fail closed.
"""
from __future__ import annotations

import argparse
import ctypes as C
from ctypes import wintypes as W
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import threading
import time

from validator_stdout_consumer import (ExpectedBinding, ExpectedContext,
                                       ConsumerRejected, consume_stdout,
                                       consume_stdout_v1)

LIMIT = 1024 * 1024
WALL = 900
GRACE = 5
# Durations for a waiter that is not inside the call that may never return.
# They are longer than GRACE so a live cancel can finish, and they are applied
# with subprocess's monotonic timeout rather than the wall clock.
CANCEL_OUTER = 8
RECOVERY_OUTER = 8
SCRIPTS = Path(__file__).resolve().parent
REGISTER = SCRIPTS.parent / 'schemas' / 'canonical_schema_register_rc6.json'


class InvocationFailed(RuntimeError):
    pass


def require(value, code):
    if not value:
        raise InvocationFailed(code)


def before_deadline(deadline):
    # Equality is expired. OS scheduling may delay cleanup, never admission.
    require(time.monotonic() < deadline, 'timeout')


def regular(path: Path, directory=False):
    # Reject reparse points in the entire chain, not just the final basename.
    for p in (path, *path.parents):
        st = p.lstat()
        require(not st.st_file_attributes & 0x400, 'reparse_path')
    require(stat.S_ISDIR(path.stat().st_mode) if directory else
            stat.S_ISREG(path.stat().st_mode), 'nonregular_path')


def digest(path):
    regular(path)
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run_id(path):
    regular(path)
    values = [line[7:] for line in path.read_text(encoding='utf-8').splitlines()
              if line.startswith('run_id=')]
    require(len(values) == 1, 'run_id_anchor')
    return values[0]


def expected_context(evidence, run, request, script):
    require(re.fullmatch(r'[0-9a-f]{32}', request), 'request_id')
    require(re.fullmatch(r'[A-Za-z0-9_.-]+', run) and '..' not in run, 'run_id')
    regular(evidence, True)
    require(run_id(evidence / 'WEAVER_FORGE_PACKAGE_IDENTITY.txt') == run and
            run_id(evidence / 'BUILD_EXIT_CODE.txt') == run, 'run_id_anchor')
    require(json.loads(REGISTER.read_bytes())['schema_register_version'] == 'rc6.5',
            'register_version')
    return ExpectedContext(request, 'host-preliminary', ExpectedBinding(
        str(evidence), run, digest(evidence / 'EVIDENCE_MANIFEST.sha256'),
        digest(evidence / 'WEAVER_FORGE_FINAL_BINDING.txt'), digest(script),
        'rc6.5', digest(REGISTER)))


def package_snapshot(script):
    # Pin trusted local Python dependencies as well as the producer/register.
    paths = {*SCRIPTS.glob('*.py'), script, REGISTER, Path(sys.executable)}
    return {str(p): digest(p) for p in paths}


class BasicLimit(C.Structure):
    _fields_ = [('process_time', C.c_longlong), ('job_time', C.c_longlong),
                ('flags', W.DWORD), ('min_ws', C.c_size_t), ('max_ws', C.c_size_t),
                ('active_limit', W.DWORD), ('affinity', C.c_size_t),
                ('priority', W.DWORD), ('scheduling', W.DWORD)]


class IO(C.Structure):
    _fields_ = [(str(i), C.c_ulonglong) for i in range(6)]


class ExtendedLimit(C.Structure):
    _fields_ = [('basic', BasicLimit), ('io', IO), ('process_memory', C.c_size_t),
                ('job_memory', C.c_size_t), ('peak_process', C.c_size_t),
                ('peak_job', C.c_size_t)]


class Accounting(C.Structure):
    _fields_ = [(str(i), C.c_longlong) for i in range(4)] + [
        ('faults', W.DWORD), ('total', W.DWORD), ('active', W.DWORD),
        ('terminated', W.DWORD)]


class StartupInfo(C.Structure):
    _fields_ = [('cb',W.DWORD), ('reserved',W.LPWSTR), ('desktop',W.LPWSTR),
        ('title',W.LPWSTR), *[(n,W.DWORD) for n in ('x','y','x_size','y_size','x_chars','y_chars','fill','flags')],
        ('show',W.WORD), ('reserved_size',W.WORD), ('reserved_bytes',C.c_void_p),
        ('stdin',W.HANDLE), ('stdout',W.HANDLE), ('stderr',W.HANDLE)]


class StartupEx(C.Structure):
    _fields_ = [('startup',StartupInfo), ('attributes',C.c_void_p)]


class ProcessInfo(C.Structure):
    _fields_ = [('process',W.HANDLE), ('thread',W.HANDLE), ('pid',W.DWORD), ('tid',W.DWORD)]


class Windows:
    def __init__(self):
        require(os.name == 'nt' and sys.version_info[:2] == (3, 14), 'platform')
        k = C.WinDLL('kernel32', use_last_error=True)
        def api(name, args, result=W.BOOL):
            f = getattr(k, name)
            f.argtypes, f.restype = args, result
            return f
        H = W.HANDLE
        self.create = api('CreateJobObjectW', [C.c_void_p, W.LPCWSTR], H)
        self.set = api('SetInformationJobObject', [H, C.c_int, C.c_void_p, W.DWORD])
        self.in_job = api('IsProcessInJob', [H, H, C.POINTER(W.BOOL)])
        self.query = api('QueryInformationJobObject', [H, C.c_int, C.c_void_p, W.DWORD, C.c_void_p])
        self.close = api('CloseHandle', [H])
        self.resume = api('ResumeThread', [H], W.DWORD)
        self.wait = api('WaitForSingleObject', [H, W.DWORD], W.DWORD)
        self.stop_job = api('TerminateJobObject', [H, W.UINT])
        self.open_job = api('OpenJobObjectW', [W.DWORD, W.BOOL, W.LPCWSTR], H)
        self.stop = api('TerminateProcess', [H, W.UINT])
        self.exit_code = api('GetExitCodeProcess', [H, C.POINTER(W.DWORD)])
        self.open = api('OpenProcess', [W.DWORD, W.BOOL, W.DWORD], H)
        self.image = api('QueryFullProcessImageNameW', [H, W.DWORD, W.LPWSTR, C.POINTER(W.DWORD)])
        self.times = api('GetProcessTimes', [H, *[C.POINTER(W.FILETIME)] * 4])
        self.flags = api('GetHandleInformation', [H, C.POINTER(W.DWORD)])
        self.init_attributes = api('InitializeProcThreadAttributeList', [C.c_void_p,W.DWORD,W.DWORD,C.POINTER(C.c_size_t)])
        self.update_attribute = api('UpdateProcThreadAttribute', [C.c_void_p,W.DWORD,C.c_size_t,C.c_void_p,C.c_size_t,C.c_void_p,C.c_void_p])
        self.delete_attributes = api('DeleteProcThreadAttributeList', [C.c_void_p], None)
        self.create_process = api('CreateProcessW', [W.LPCWSTR,W.LPWSTR,C.c_void_p,C.c_void_p,W.BOOL,W.DWORD,C.c_void_p,W.LPCWSTR,C.POINTER(StartupEx),C.POINTER(ProcessInfo)])

    def check(self, ok):
        if not ok:
            raise C.WinError(C.get_last_error())
        return ok

    def identity(self, h):
        name, size = C.create_unicode_buffer(32768), W.DWORD(32768)
        self.check(self.image(h, 0, name, C.byref(size)))
        ts = [W.FILETIME() for _ in range(4)]
        self.check(self.times(h, *(C.byref(t) for t in ts)))
        return name.value, (ts[0].dwHighDateTime << 32) | ts[0].dwLowDateTime

    def parent(self, pid, creation=None):
        h = self.check(self.open(0x100000 | 0x1000, False, pid))
        try:
            image, token = self.identity(h)
            allowed = {Path('C:/Program Files/Git/bin/bash.exe'),
                       Path('C:/Program Files/Git/usr/bin/bash.exe')}
            require(Path(image) in allowed, 'parent_image')
            require(creation is None or creation == token, 'parent_creation')
            require(self.wait(h, 0) == 258, 'parent_exited')
            return h, token
        except BaseException:
            self.close(h)
            raise

    def spawn_in_job(self, argv, env, cwd, job, handles, command_line):
        # Atomic job association closes the owner-killed-between-create-and-assign
        # gap. Never fall back to a suspended but unowned process on older OSes.
        size = C.c_size_t()
        self.init_attributes(None, 2, 0, C.byref(size))
        require(size.value > 0, 'startup_attributes')
        attributes = C.create_string_buffer(size.value)
        self.check(self.init_attributes(attributes,2,0,C.byref(size)))
        try:
            inherited = (W.HANDLE * len(handles))(*handles)
            jobs = (W.HANDLE * 1)(job)
            self.check(self.update_attribute(attributes,0,0x20002,inherited,C.sizeof(inherited),None,None))
            self.check(self.update_attribute(attributes,0,0x2000D,jobs,C.sizeof(jobs),None,None))
            si = StartupEx()
            si.startup.cb = C.sizeof(si)
            si.startup.flags = 0x100  # STARTF_USESTDHANDLES
            si.startup.stdin,si.startup.stdout,si.startup.stderr = handles
            si.attributes = C.cast(attributes,C.c_void_p)
            command = C.create_unicode_buffer(command_line)
            block = C.create_unicode_buffer('\0'.join(k+'='+v for k,v in sorted(env.items(),key=lambda x:x[0].upper()))+'\0\0')
            info = ProcessInfo()
            self.check(self.create_process(argv[0],command,None,None,True,
                0x4 | 0x80000 | 0x400 | 0x08000000,block,str(cwd),C.byref(si),C.byref(info)))
            return info.process, info.thread, info.pid
        finally:
            self.delete_attributes(attributes)

    def active(self, job):
        a = Accounting()
        self.check(self.query(job, 1, C.byref(a), C.sizeof(a), None))
        return a.active


def job_name(request):
    require(re.fullmatch(r'[0-9a-f]{32}', request), 'request_id')
    return 'Local\\WT-WF-H-' + request


def publish_owner(workspace, context, win):
    """Private execution-control data, not evidence/Schema/Contract output.

    Published only after a NEW named job is configured, before any child exists.
    The cancellation client must validate request + parent + native identity.
    """
    request, parent_pid, parent_creation = context
    current = win.check(win.open(0x1000, False, os.getpid()))
    try:
        _, creation = win.identity(current)
    finally:
        win.close(current)
    data = dict(request=request, pid=os.getpid(), creation=creation,
                parent_pid=parent_pid, parent_creation=parent_creation)
    raw = json.dumps(data, ensure_ascii=True, separators=(',', ':')).encode('ascii')
    dest, temp = workspace / 'OWNER.json', workspace / 'OWNER.pending'
    require(not dest.exists(), 'owner_exists')
    with temp.open('xb') as f:
        require(f.write(raw) == len(raw), 'owner_short_write')
        f.flush()
        os.fsync(f.fileno())
    temp.replace(dest)
    regular(dest)
    require(dest.read_bytes() == raw, 'owner_hash')


def cancel_owned(workspace, request, parent_pid, parent_creation, *, win=None):
    """Bounded, identity-checked stop; no STOP write and no process enumeration.

    A temporary query/terminate job handle is opened ONLY after validation of
    the live adapter identity. Explicit job termination precedes owner exit;
    owner signaled + job active zero are mandatory for a confirmed return.
    """
    deadline = time.monotonic() + GRACE
    win = Windows() if win is None else win
    parent, _ = win.parent(parent_pid, parent_creation)
    owner = job = None
    try:
        regular(workspace, True)
        regular(workspace / 'CLAIM')
        require((workspace / 'CLAIM').read_bytes() == request.encode('ascii'), 'cancel_claim')
        name = job_name(request)
        path = workspace / 'OWNER.json'
        while not path.exists():
            require(time.monotonic() < deadline, 'cancel_owner_unavailable')
            time.sleep(.01)
        regular(path)
        with path.open('rb') as f:
            raw = f.read(4097)
        require(len(raw) <= 4096, 'cancel_owner_record')
        info = json.loads(raw)
        require(type(info) is dict and set(info) == {'request','pid','creation','parent_pid','parent_creation'}, 'cancel_owner_record')
        require(info['request'] == request and info['parent_pid'] == parent_pid and
                info['parent_creation'] == parent_creation, 'cancel_owner_context')
        require(type(info['pid']) is int and info['pid'] > 0 and
                type(info['creation']) is int, 'cancel_owner_identity')
        owner = win.check(win.open(0x100000 | 0x1000 | 1, False, info['pid']))
        image, creation = win.identity(owner)
        require(Path(image) == Path(sys.executable) and creation == info['creation'], 'cancel_owner_identity')
        require(time.monotonic() < deadline, 'cancel_reap_unconfirmed')
        # A colliding job cannot have produced this exclusive ownership record.
        job = win.open_job(0x4 | 0x8, False, name)
        if job:
            win.check(win.stop_job(job, 93))
        # Even if job lookup fails (e.g. capture already closed it), stop the
        # verified owner, not a bare PID; missing job observation stays failure.
        if win.wait(owner, 0) == 258:
            stopped = win.stop(owner, 94)
            if not stopped:
                require(win.wait(owner, 0) == 0, 'cancel_stop_failed')
        remaining = int(max(0, deadline-time.monotonic()) * 1000)
        require(win.wait(owner, remaining) == 0, 'cancel_reap_unconfirmed')
        require(bool(job), 'cancel_reap_unconfirmed')
        while win.active(job):
            require(time.monotonic() < deadline, 'cancel_reap_unconfirmed')
            time.sleep(.01)
        require(time.monotonic() < deadline, 'cancel_reap_unconfirmed')
    finally:
        if job:
            win.close(job)
        if owner:
            win.close(owner)
        win.close(parent)


def cancel_worker_argv(workspace, request, parent_pid, parent_creation, *, block=False):
    argv = [sys.executable, '-E', '-s', '-B', str(Path(__file__).resolve()),
            '--cancel', '--parent-pid', str(parent_pid),
            '--parent-creation', str(parent_creation),
            '--workspace', str(workspace), '--request', request]
    if block:
        argv.append('--test-block')
    return argv


def run_bounded(argv, seconds):
    """Wait outside the child. A child stuck in a Win32 call does not hold this wait.

    Returns (exited, returncode, stdout). exited is false only when the child
    is still alive after TerminateProcess and a short confirmation wait.
    subprocess measures the timeout with time.monotonic. This cannot make a
    kernel that stops servicing WaitForSingleObject return.
    """
    require(seconds > 0, 'budget')
    proc = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        out, _err = proc.communicate(timeout=seconds)
        return True, proc.returncode, out
    except subprocess.TimeoutExpired:
        proc.kill()
        try:
            out, _err = proc.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            return False, None, b''
        return True, proc.returncode, out


def bounded_stop(workspace, request, parent_pid, parent_creation, *,
                 hang_first=False, cancel_outer=CANCEL_OUTER, recovery_outer=RECOVERY_OUTER):
    """One identity-checked cancel, then one recovery, each under its own bound.

    The recovery worker is the same cancel and does not receive a test block.
    Confirmed means that worker exited 0 and reported OWNED_TREE_STOPPED.
    Killing a worker that never returns is an attempt, not confirmation.
    """
    exited, code, out = run_bounded(
        cancel_worker_argv(workspace, request, parent_pid, parent_creation, block=hang_first),
        cancel_outer)
    if exited and code == 0 and b'OWNED_TREE_STOPPED' in out:
        return True
    exited, code, out = run_bounded(
        cancel_worker_argv(workspace, request, parent_pid, parent_creation),
        recovery_outer)
    if exited and code == 0 and b'OWNED_TREE_STOPPED' in out:
        return True
    raise InvocationFailed('cancel_reap_unconfirmed')


@dataclass(frozen=True)
class Capture:
    process_exit: int
    stdout_sha256: str
    stderr_sha256: str
    child_pid: int
    command: str
    deadline: float


def capture(argv, workspace, parent, win, *, timeout=WALL, grace=GRACE,
            deadline=None, owner_context=None):
    """One suspended child. All exceptional paths stop/wait the owned job.

    No return (even for a valid frame) before job empty + both EOFs + saved-byte
    re-read. Abrupt owner loss relies on the sole noninherited job handle; it
    cannot guarantee capture or error-record durability.
    """
    import msvcrt
    require(0 < timeout <= WALL and 0 < grace <= GRACE, 'budget')
    deadline = time.monotonic() + timeout if deadline is None else deadline
    before_deadline(deadline)
    argv = tuple(argv)
    command_line = subprocess.list2cmdline(argv)
    name = job_name(owner_context[0]) if owner_context else None
    C.set_last_error(0)
    job = win.check(win.create(None, name))
    if name and C.get_last_error() == 183:
        win.close(job)  # never terminate an existing foreign/colliding job
        raise InvocationFailed('job_collision')
    hp = ht = None
    reads, writes, threads = [], [], []
    errors = []
    hashes = {}
    failed = threading.Event()
    null = None
    pending = None
    try:
        flags = W.DWORD()
        win.check(win.flags(job, C.byref(flags)))
        require(not flags.value & 1, 'job_inheritance')
        limits = ExtendedLimit()
        limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        win.check(win.set(job, 9, C.byref(limits), C.sizeof(limits)))
        if owner_context:
            publish_owner(workspace, owner_context, win)
        for _ in range(2):
            r, w = os.pipe()
            os.set_inheritable(w, True)
            reads.append(r)
            writes.append(w)
        null = open(os.devnull, 'rb')
        os.set_inheritable(null.fileno(), True)
        si = subprocess.STARTUPINFO()
        si.dwFlags = subprocess.STARTF_USESTDHANDLES
        si.hStdInput = msvcrt.get_osfhandle(null.fileno())
        si.hStdOutput, si.hStdError = [msvcrt.get_osfhandle(w) for w in writes]
        # No credentials/PYTHONPATH/user-site from the calling environment.
        env = {k: v for k, v in os.environ.items() if k.upper() in
               ('SYSTEMROOT', 'WINDIR', 'COMSPEC', 'TEMP', 'TMP')}
        env['PATH'] = str(Path(sys.executable).parent) + os.pathsep + str(Path(os.environ['SYSTEMROOT']) / 'System32')
        require(win.wait(parent, 0) == 258, 'parent_exited')
        before_deadline(deadline)
        hp, ht, pid = win.spawn_in_job(argv, env, workspace, job,
            [si.hStdInput, si.hStdOutput, si.hStdError], command_line)
        member = W.BOOL()
        win.check(win.in_job(hp, job, C.byref(member)))
        require(member.value, 'job_membership')
        for w in writes:
            os.close(w)
        writes.clear()
        null.close()
        null = None
        def drain(fd, name):
            h = hashlib.sha256()
            size = 0
            try:
                with os.fdopen(fd, 'rb', buffering=0) as inp, (workspace / name).open('xb', buffering=0) as out:
                    while block := inp.read(8192):
                        if size + len(block) > LIMIT:
                            raise InvocationFailed('capture_limit')
                        size += len(block)
                        require(out.write(block) == len(block), 'capture_short_write')
                        h.update(block)
                    os.fsync(out.fileno())
                hashes[name] = h.hexdigest()
            except BaseException as exc:
                errors.append(exc)
                failed.set()
        for fd, name in zip(reads, ('VALIDATOR_STDOUT.txt', 'VALIDATOR_STDERR.txt')):
            t = threading.Thread(target=drain, args=(fd, name), daemon=True)
            t.start()
            threads.append(t)
        reads.clear()  # readers now own the descriptors
        require(win.wait(parent, 0) == 258, 'parent_exited')
        before_deadline(deadline)
        require(win.resume(ht) != 0xFFFFFFFF, 'resume_failed')
        win.close(ht)
        ht = None
        while win.wait(hp, 0) == 258:
            require(win.wait(parent, 0) == 258, 'parent_exited')
            require(not failed.is_set(), 'capture_failed')
            before_deadline(deadline)
            time.sleep(0.02)
        require(win.wait(hp, 0) == 0, 'child_wait')
        exit_observed = time.monotonic()
        # A child that exits at or after the wall deadline is never admitted,
        # even when its frame is complete. Grace below does not move this fact.
        require(exit_observed < deadline, 'timeout')
        code = W.DWORD()
        win.check(win.exit_code(hp, C.byref(code)))
        # Descendant reap is a separate grace budget. Credit only time actually
        # spent, and only up to `grace`, so it cannot reject an in-time exit
        # or extend the wall budget past the grace that was used.
        grace_started = exit_observed
        reap_deadline = grace_started + grace
        while win.active(job) and time.monotonic() < reap_deadline:
            time.sleep(0.01)
        require(win.active(job) == 0, 'remaining_writer')
        for t in threads:
            t.join(max(0, reap_deadline - time.monotonic()))
        grace_spent = time.monotonic() - grace_started
        if grace_spent < 0:
            grace_spent = 0.0
        if grace_spent > grace:
            grace_spent = grace
        admit_deadline = deadline + grace_spent
        require(not any(t.is_alive() for t in threads), 'capture_eof')
        require(not errors and len(hashes) == 2, 'capture_failed')
        require(win.wait(parent, 0) == 258, 'host_interrupted')
        for name, h in hashes.items():
            require(digest(workspace / name) == h, 'capture_hash')
        require(exit_observed < deadline, 'timeout')
        before_deadline(admit_deadline)
        return Capture(code.value, hashes['VALIDATOR_STDOUT.txt'], hashes['VALIDATOR_STDERR.txt'], pid, command_line, admit_deadline)
    except BaseException as exc:
        pending = exc
        exc.validator_command = command_line
        raise
    finally:
        # This also covers setup/assign/reader failures and a still-suspended child.
        try:
            if hp and win.wait(hp, 0) == 258:
                win.check(win.stop(hp, 92))
            win.check(win.stop_job(job, 93))
            deadline = time.monotonic() + grace
            while win.active(job):
                require(time.monotonic() < deadline, 'job_reap_failed')
                time.sleep(0.01)
            if hp:
                require(win.wait(hp, int(max(0, deadline - time.monotonic()) * 1000)) == 0, 'child_reap_failed')
                if pending is not None:
                    observed_exit = W.DWORD()
                    win.check(win.exit_code(hp, C.byref(observed_exit)))
                    pending.process_exit = observed_exit.value
            for w in writes:
                os.close(w)
            if null:
                null.close()
            for fd in reads:
                os.close(fd)
            for t in threads:
                t.join(max(0, deadline - time.monotonic()))
            require(not any(t.is_alive() for t in threads), 'writer_reap_failed')
        finally:
            if ht:
                win.close(ht)
            if hp:
                win.close(hp)
            win.check(win.close(job))


def invoke(evidence, run, workspace, request, parent_pid, parent_creation,
           *, test_script=None, timeout=WALL):
    require(0 < timeout <= WALL, 'budget')
    deadline = time.monotonic() + timeout
    win = Windows()
    parent, _ = win.parent(parent_pid, parent_creation)
    captured = None
    try:
        regular(workspace, True)
        # A one-shot claim prevents stale/replay adoption, even after a crash.
        with (workspace / 'CLAIM').open('xb') as f:
            f.write(request.encode('ascii'))
        regular(evidence, True)
        evidence = evidence.resolve()
        require(not workspace.resolve().is_relative_to(evidence), 'workspace_inside_evidence')
        script = test_script or SCRIPTS / 'validate_witness_evidence.py'
        regular(script)
        script = script.resolve()
        context = expected_context(evidence, run, request, script)
        snapshot = package_snapshot(script)
        argv = [sys.executable, '-E', '-s', '-B', str(script), '--host-preliminary',
                str(evidence), '--result-format', 'framed-json-full-v1', '--result-request-id', request]
        before_deadline(deadline)
        captured = capture(argv, workspace, parent, win, timeout=timeout,
                           deadline=deadline, owner_context=(request, parent_pid, parent_creation))
        # Capture.deadline is the wall deadline plus grace actually used.
        deadline = captured.deadline
        before_deadline(deadline)
        require(package_snapshot(script) == snapshot and
                expected_context(evidence, run, request, script) == context, 'context_changed')
        regular(workspace / 'VALIDATOR_STDOUT.txt')
        with (workspace / 'VALIDATOR_STDOUT.txt').open('rb') as saved:
            raw = saved.read(LIMIT + 1)
        require(len(raw) <= LIMIT and hashlib.sha256(raw).hexdigest() == captured.stdout_sha256, 'capture_hash')
        observation = consume_stdout('framed-json-full-v1', raw, context, captured.process_exit)
        before_deadline(deadline)
        return captured, observation
    except BaseException as exc:
        if captured is not None:
            exc.process_exit = captured.process_exit
            exc.stdout_sha256 = captured.stdout_sha256
            exc.stderr_sha256 = captured.stderr_sha256
            exc.validator_command = captured.command
        raise
    finally:
        win.close(parent)


def main():
    # Host-only control protocol has fixed LF bytes, independent of Windows text IO.
    sys.stdout.reconfigure(encoding='utf-8', newline='\n')
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--parent-pid', type=int, required=True)
    p.add_argument('--parent-token', action='store_true')
    p.add_argument('--allocate', action='store_true')
    p.add_argument('--cancel', action='store_true')
    p.add_argument('--bounded-stop', action='store_true')
    p.add_argument('--test-block', action='store_true',
                   help='test-only delay before cancel; not a live Host control')
    p.add_argument('--parent-creation', type=int)
    p.add_argument('--evidence', type=Path)
    p.add_argument('--run')
    p.add_argument('--workspace', type=Path)
    p.add_argument('--request')
    p.add_argument('--test-script', type=Path, help='explicit sourced-test-only override; never live Host')
    a = p.parse_args()
    c = None
    try:
        if a.allocate:
            require(a.workspace is not None and a.evidence is not None, 'arguments')
            for path in (a.workspace.parent, a.evidence):
                for peer in (path, *path.parents):
                    if peer.exists() or peer.is_symlink():
                        require(not peer.lstat().st_file_attributes & 0x400, 'reparse_path')
            require(not a.workspace.resolve().is_relative_to(a.evidence.resolve()), 'workspace_inside_evidence')
            a.workspace.parent.mkdir(parents=True, exist_ok=True)
            a.workspace.mkdir()  # exclusive: never delete/reuse an invocation
            return 0
        if a.bounded_stop:
            require(all(x is not None for x in (a.workspace, a.request, a.parent_creation)), 'arguments')
            try:
                bounded_stop(a.workspace, a.request, a.parent_pid, a.parent_creation)
            except InvocationFailed:
                print('UNCONFIRMED')
                return 2
            print('OWNED_TREE_STOPPED')
            return 0
        if a.cancel:
            require(all(x is not None for x in (a.workspace, a.request, a.parent_creation)), 'arguments')
            # Reached only after the outer waiter has already returned. A test
            # block stands in for a Win32 call that does not return; the outer
            # waiter must kill this process before cancel_owned runs.
            if a.test_block:
                time.sleep(45)
            cancel_owned(a.workspace, a.request, a.parent_pid, a.parent_creation)
            print('OWNED_TREE_STOPPED')
            return 0
        if a.parent_token:
            w = Windows()
            h, token = w.parent(a.parent_pid)
            w.close(h)
            print(token)
            return 0
        require(all(x is not None for x in (a.parent_creation, a.evidence, a.run, a.workspace, a.request)), 'arguments')
        c, observation = invoke(a.evidence, a.run, a.workspace, a.request,
                               a.parent_pid, a.parent_creation, test_script=a.test_script)
        ok = observation.structural_status == 'PASS' and observation.error_count == 0 and c.process_exit == 0
        # Fixed Host-only protocol, never shell code. No computed ceiling transfer.
        before_deadline(c.deadline)
        print(f'{c.process_exit}|{observation.structural_status}|{c.stdout_sha256}|{c.stderr_sha256}|none|{c.command}')
        return 0 if ok else 1
    except (InvocationFailed, ConsumerRejected, OSError, ValueError, KeyError) as exc:
        if c is not None:
            exc.process_exit = c.process_exit
            exc.stdout_sha256, exc.stderr_sha256 = c.stdout_sha256, c.stderr_sha256
            exc.validator_command = c.command
        code = exc.code if isinstance(exc, ConsumerRejected) else str(exc) if isinstance(exc, InvocationFailed) else 'control_failure'
        # Preserve observed invocation facts even when there is no observation.
        # Empty exit means unavailable, never falsely claim an executed child did
        # not start. This is still only a non-Contract invocation diagnostic.
        print(f'{getattr(exc,"process_exit","")}|ABSENT|{getattr(exc,"stdout_sha256","")}|{getattr(exc,"stderr_sha256","")}|{code}|{getattr(exc,"validator_command","")}')
        return 2


if __name__ == '__main__':
    raise SystemExit(main())

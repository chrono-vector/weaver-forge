"""H-only integration tests. No production Host main, Docker/Cargo or network."""
import hashlib
import io
from contextlib import contextmanager, redirect_stdout
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import host_validator_invocation as h
import test_phase3f_host_validator_gate as gate
import test_phase3f_validator_prerequisites as prerequisites
_find_bash = gate._find_bash


def snapshot(root):
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob('*') if p.is_file()}


def audit_inventory(label, before, after):
    def hash_inventory(value):
        return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()
    print(json.dumps({'case':label, 'before':hash_inventory(before), 'after':hash_inventory(after),
        'file_count':len(before), 'manifest_before':before.get('EVIDENCE_MANIFEST.sha256'),
        'manifest_after':after.get('EVIDENCE_MANIFEST.sha256'),
        'binding_before':before.get('WEAVER_FORGE_FINAL_BINDING.txt'),
        'binding_after':after.get('WEAVER_FORGE_FINAL_BINDING.txt')}),flush=True)


class HostInvocationTests(unittest.TestCase):
    def setUp(self):
        self.fx = gate.Phase3FHostValidatorGateTests()
        self.fx.setUp()
        self.addCleanup(self.fx.tearDown)
        self.win = h.Windows()

    def _sealed_fixture(self):
        fixture = prerequisites.Phase3FValidatorPrerequisites()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        evidence = fixture._derive_current_fixture('host-preliminary')
        run = prerequisites._read_current_field(evidence/'BUILD_EXIT_CODE.txt','run_id')
        return evidence, f'EVIDENCE_DIR={shlex.quote(evidence.as_posix())}\nRUN_ID={shlex.quote(run)}\n'

    def test_h1_real_t1_to_host_gate_and_regular_fail(self):
        fixture = prerequisites.Phase3FValidatorPrerequisites()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        evidence = fixture._derive_current_fixture('host-preliminary')
        run = prerequisites._read_current_field(evidence / 'BUILD_EXIT_CODE.txt', 'run_id')
        before = snapshot(evidence)
        body = f'''EVIDENCE_DIR={shlex.quote(evidence.as_posix())}
RUN_ID={shlex.quote(run)}
VALIDATOR_SCRIPT={shlex.quote(str(h.SCRIPTS / 'validate_witness_evidence.py'))}
invoke_host_preliminary_validator
evaluate_host_automated_structural_gate
printf 'GATE=%s\\n' "$HOST_VALIDATOR_GATE_OK"
'''
        cp = self.fx._run_sourced(body)
        self.assertEqual(cp.returncode, 0, cp.stderr + cp.stdout)
        self.assertIn('GATE=yes', cp.stdout)
        self.assertEqual(snapshot(evidence), before)
        # A valid producer FAIL may retain computed PASS. No Host ceiling synthesis.
        p = evidence / 'POST_BUILD_INTEGRITY.txt'
        p.write_bytes(p.read_bytes().replace(b'status=OK', b'status=FAILED', 1))
        failed = snapshot(evidence)
        cp = self.fx._run_sourced(body.replace('invoke_host_preliminary_validator', 'invoke_host_preliminary_validator || true').replace('evaluate_host_automated_structural_gate', 'evaluate_host_automated_structural_gate || true'))
        self.assertIn('GATE=no', cp.stdout)
        self.assertEqual(snapshot(evidence), failed)
        print('H1 independent sealed fixture: actual T1 PASS and FAIL; no-write confirmed', flush=True)

    def test_h2_fresh_request_and_stale_frame_rejected(self):
        cp = self.fx._run_sourced('invoke_host_preliminary_validator\nprintf "REQ=%s\\n" "$VALIDATOR_REQUEST_ID"')
        self.assertEqual(cp.returncode, 0, cp.stderr)
        old = self.fx._stdout_path().read_bytes()
        self.fx.mock_validator.write_text('import sys\nsys.stdout.buffer.write(' + repr(old) + ')\n', encoding='utf-8')
        cp2 = self.fx._run_sourced('invoke_host_preliminary_validator || true\nprintf "REQ=%s REASON=%s\\n" "$VALIDATOR_REQUEST_ID" "$VALIDATOR_ERROR_REASON"')
        self.assertIn('REASON=request_mismatch', cp2.stdout)
        self.assertNotEqual(cp.stdout.strip().split('=')[1], cp2.stdout.split(' ')[0].split('=')[1])
        print('H2 distinct requests and old real capture replay rejected', flush=True)

    def test_h2_context_independent_and_claim_exclusive(self):
        w = self.fx.workspace / 'claim'
        w.mkdir()
        with self.assertRaises(h.InvocationFailed):
            h.expected_context(self.fx.evidence, 'wrong-run', 'a'*32, self.fx.mock_validator)
        # Claimed namespaces cannot be automatically retried or overwritten.
        (w / 'CLAIM').write_bytes(b'old')
        parent = self.win.check(self.win.open(0x100000 | 0x1000, False, os.getpid()))
        with patch.object(h.Windows, 'parent', return_value=(parent, 1)):
            with self.assertRaises(FileExistsError):
                h.invoke(self.fx.evidence, 'phase3f-b-test-run', w, 'b'*32, 0, 1,
                         test_script=self.fx.mock_validator)
        with self.assertRaises(h.InvocationFailed):
            h.regular(self.fx.evidence)

    def _capture(self, source, *, timeout=2):
        w = self.fx.workspace / 'capture'
        w.mkdir()
        parent = self.win.check(self.win.open(0x100000 | 0x1000, False, os.getpid()))
        try:
            return h.capture([sys.executable, '-I', '-B', '-c', source], w, parent,
                             self.win, timeout=timeout, grace=2)
        finally:
            self.win.close(parent)

    def test_h3_exact_both_limits_and_saved_hash(self):
        c = self._capture("import os;os.write(1,b'x'*1048576);os.write(2,b'y'*1048576)")
        for name, expected in [('VALIDATOR_STDOUT.txt', c.stdout_sha256), ('VALIDATOR_STDERR.txt', c.stderr_sha256)]:
            p = self.fx.workspace / 'capture' / name
            self.assertEqual(p.stat().st_size, h.LIMIT)
            self.assertEqual(h.digest(p), expected)
        print('H3 stdout/stderr exactly 1MiB accepted and saved/re-read hashes equal', flush=True)

    def test_h3_stdout_overflow_stops_child(self):
        with self.assertRaises(h.InvocationFailed):
            self._capture("import os,time;os.write(1,b'x'*1048577);time.sleep(8)")
        self.assertLessEqual((self.fx.workspace / 'capture/VALIDATOR_STDOUT.txt').stat().st_size, h.LIMIT)

    def test_h3_stderr_overflow_stops_child(self):
        with self.assertRaises(h.InvocationFailed):
            self._capture("import os,time;os.write(2,b'x'*1048577);time.sleep(8)")

    def test_h3_capture_write_failure_is_not_success(self):
        original = Path.open
        def broken(path, *args, **kwargs):
            if path.name == 'VALIDATOR_STDOUT.txt':
                raise OSError('injected capture write failure')
            return original(path, *args, **kwargs)
        with patch.object(Path, 'open', broken):
            with self.assertRaises(h.InvocationFailed):
                self._capture("import time;time.sleep(8)")

    def test_h4_timeout_streaming_tree_is_reaped(self):
        # The child records the descendant it alone creates; no arbitrary PID kill.
        meta = self.fx.workspace / 'child.json'
        child = "import time;time.sleep(8)"
        code = ('import os,sys,json,subprocess,time\n'
                f'p=subprocess.Popen([sys.executable,"-I","-c",{child!r}])\n'
                f'open({str(meta)+".pending"!r},"w").write(json.dumps([os.getpid(),p.pid]))\n'
                f'os.replace({str(meta)+".pending"!r},{str(meta)!r})\n'
                'while True:\n os.write(1,b"x"*512);os.write(2,b"y"*512);time.sleep(.01)\n')
        # Retain verified process objects WHILE ALIVE. Reopening bare PIDs after
        # all job handles close can observe an unrelated reused PID.
        original=self.win.spawn_in_job
        state={};held=[];errors=[];done=threading.Event()
        def started(*args):
            result=original(*args);state['job']=args[3];return result
        def observe():
            try:
                until=time.monotonic()+3
                while not meta.exists():
                    if done.is_set() or time.monotonic()>=until:
                        raise AssertionError('timeout actors not observed before cleanup')
                    time.sleep(.005)
                for pid in json.loads(meta.read_text()):
                    handle=self.win.check(self.win.open(0x100000|0x1000,False,pid))
                    held.append(handle)
                    self.assertEqual(Path(self.win.identity(handle)[0]),Path(sys.executable))
                    member=h.W.BOOL()
                    self.win.check(self.win.in_job(handle,state['job'],h.C.byref(member)))
                    self.assertTrue(member.value,'observed actor is not in the owned job')
            except BaseException as error:
                errors.append(error)
        observer=threading.Thread(target=observe,daemon=True);observer.start()
        try:
            with patch.object(self.win,'spawn_in_job',side_effect=started):
                with self.assertRaisesRegex(h.InvocationFailed, 'timeout'):
                    self._capture(code, timeout=.6)
            done.set();observer.join(3)
            self.assertFalse(observer.is_alive())
            self.assertEqual(errors,[])
            self.assertEqual(len(held),2)
            for handle in held:self.assertEqual(self.win.wait(handle,0),0)
            print('H4 timeout: two live actors verified in owned job, retained handles both signaled after reap',flush=True)
        finally:
            done.set();observer.join(3)
            for handle in held:self.win.close(handle)

    def test_h4_membership_failure_never_resumes_child(self):
        marker = self.fx.workspace / 'must-not-run'
        original = self.win.spawn_in_job
        held = []
        def record_owned(*args):
            process, thread, pid = original(*args)
            duplicate = self.win.check(self.win.open(0x100000|0x1000,False,pid))
            self.assertEqual(self.win.identity(duplicate),self.win.identity(process))
            held.append(duplicate)
            return process,thread,pid
        try:
            with patch.object(self.win,'spawn_in_job',side_effect=record_owned), patch.object(self.win,'in_job',return_value=0):
                with self.assertRaises(OSError):
                    self._capture(f'open({str(marker)!r},"w").write("unsafe")')
            self.assertFalse(marker.exists())
            self.assertEqual(len(held),1)
            self.assertEqual(self.win.wait(held[0],2000),0)
        finally:
            for handle in held:
                self.win.close(handle)

    def test_h4_spawn_failure_and_abnormal_exit(self):
        c = self._capture('import os;os._exit(127)')
        self.assertEqual(c.process_exit, 127)
        # Separate workspace, no retry of a failed invocation.
        parent = self.win.check(self.win.open(0x100000 | 0x1000, False, os.getpid()))
        w = self.fx.workspace / 'missing';w.mkdir()
        try:
            with self.assertRaises(OSError):
                h.capture([str(w / 'missing.exe')], w, parent, self.win, timeout=1)
        finally:
            self.win.close(parent)

    def test_h5_all_seal_phases_err_exit_preserve_inventory(self):
        evidence, context = self._sealed_fixture()
        for phase in ('SEALING', 'MANIFEST_READY', 'SEALED', 'VALIDATING', 'CONSUMED'):
            for event in ('ERR', 'EXIT'):
                before = snapshot(evidence)
                body = context + f'''HOST_EVIDENCE_PHASE={phase}
CURRENT_STAGE={phase}_{event}
HOST_MAIN_ACTIVE=YES
trap on_err ERR
trap on_host_exit EXIT
'''
                body += 'false\n' if event == 'ERR' else 'exit 0\n'
                cp = self.fx._run_sourced(body)
                self.assertNotEqual(cp.returncode, 0, cp.stdout + cp.stderr)
                after = snapshot(evidence)
                audit_inventory(phase+'_'+event,before,after)
                self.assertEqual(after, before)
        print('H5 five phases x ERR/EXIT: covered inventory unchanged, nonzero', flush=True)

    def test_h5_real_signals_during_adapter_capture(self):
        evidence, context = self._sealed_fixture()
        # Actual signals target only our sourced Bash. Native child is managed by adapter.
        for sig, expected in [('INT', 130), ('TERM', 143), ('HUP', 129)]:
            meta = self.fx.workspace / (sig + '-child.pid')
            self.fx.mock_validator.write_text(f'import os,time\nopen({str(meta)!r},"w").write(str(os.getpid()))\ntime.sleep(8)\n', encoding='utf-8')
            before = snapshot(evidence)
            script = self.fx._source_prelude() + context + f'''
HOST_EVIDENCE_PHASE=VALIDATING
HOST_MAIN_ACTIVE=NO
trap on_host_int INT
trap on_host_term TERM
trap on_host_hup HUP
trap on_host_exit EXIT
printf '%s' "$$" > {shlex.quote(str(self.fx.workspace / 'bash.pid'))}
invoke_host_preliminary_validator
'''
            p = subprocess.Popen([_find_bash(), '-c', script], cwd=h.SCRIPTS, env=self.fx._bash_env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            handle = None
            try:
                deadline = time.monotonic() + 8
                while not meta.exists() and time.monotonic() < deadline and p.poll() is None:
                    time.sleep(.02)
                self.assertTrue(meta.exists(), 'managed child not started')
                pid = int(meta.read_text())
                handle = self.win.check(self.win.open(0x100000 | 0x1000, False, pid))
                self.assertEqual(Path(self.win.identity(handle)[0]), Path(sys.executable))
                msys = (self.fx.workspace / 'bash.pid').read_text()
                cp = subprocess.run([_find_bash(), '-c', 'kill -' + sig + ' "$1"', '--', msys], capture_output=True, timeout=5)
                self.assertEqual(cp.returncode, 0)
                out, err = p.communicate(timeout=8)
                self.assertEqual(p.returncode, expected, (out, err))
                self.assertEqual(self.win.wait(handle, 2000), 0, 'child still writing')
                after = snapshot(evidence)
                audit_inventory('signal_'+sig,before,after)
                self.assertEqual(after, before)
                print('H4/H5 real Bash ' + sig + ': child stopped, covered bytes unchanged', flush=True)
            finally:
                if p.poll() is None:
                    p.terminate();p.communicate(timeout=10)
                if handle:
                    stopped = self.win.wait(handle, 6000)
                    self.win.close(handle)
                    self.assertEqual(stopped, 0)

    def test_h6_human_only_pass_and_exact_record_fields(self):
        from test_phase3f_host_validator_gate import PASS_LINE
        self.fx._install_mock_validator(exit_code=0, stdout=PASS_LINE+'\n', framed=False)
        cp = self.fx._run_sourced('invoke_host_preliminary_validator || true\nevaluate_host_automated_structural_gate || true\nprintf "GATE=%s REASON=%s\\n" "$HOST_VALIDATOR_GATE_OK" "$VALIDATOR_ERROR_REASON"')
        self.assertIn('GATE=no REASON=frame_boundary', cp.stdout)


    def test_h3_native_reparse_path_rejected(self):
        import _winapi
        junction = self.fx.workspace / 'junction'
        _winapi.CreateJunction(str(self.fx.evidence), str(junction))
        try:
            with self.assertRaisesRegex(h.InvocationFailed, 'reparse_path'):
                h.regular(junction, True)
        finally:
            os.rmdir(junction)  # remove only the owned junction, not its target
        self.assertTrue(self.fx.evidence.is_dir())

    def test_h3_host_record_write_failure_closes_gate(self):
        cp = self.fx._run_sourced('''write_host_file_atomic() { return 1; }
invoke_host_preliminary_validator || true
evaluate_host_automated_structural_gate || true
printf 'GATE=%s REASON=%s\\n' "$HOST_VALIDATOR_GATE_OK" "$VALIDATOR_ERROR_REASON"
''')
        self.assertIn('GATE=no REASON=validator_result_missing', cp.stdout)

    def test_h5_phase_boundary_precedes_manifest_generation(self):
        text = (h.SCRIPTS/'run_witness_narrow_build.sh').read_text(encoding='utf-8')
        metadata = text.index('append_host_run_metadata_entry "final_binding_written"')
        sealing = text.index('HOST_EVIDENCE_PHASE="SEALING"')
        manifest = text.index('"${_inv_py}" "${_inv_script}" --write-manifest')
        ready = text.index('HOST_EVIDENCE_PHASE="MANIFEST_READY"')
        binding = text.index('if ! write_weaver_forge_final_binding; then')
        sealed = text.index('HOST_EVIDENCE_PHASE="SEALED"')
        validating = text.index('HOST_EVIDENCE_PHASE="VALIDATING"')
        consumed = text.index('HOST_EVIDENCE_PHASE="CONSUMED"')
        self.assertEqual(sorted([metadata,sealing,manifest,ready,binding,sealed,validating,consumed]),
                         [metadata,sealing,manifest,ready,binding,sealed,validating,consumed])

    def test_h2_context_drift_and_wrong_parent_token(self):
        from dataclasses import replace
        base = h.expected_context(self.fx.evidence, 'phase3f-b-test-run', 'c'*32, self.fx.mock_validator)
        for field in ('final_binding_sha256', 'schema_register_sha256', 'validator_script_sha256'):
            work = self.fx.workspace / field;work.mkdir()
            changed = replace(base, binding=replace(base.binding, **{field:'0'*64}))
            parent = self.win.check(self.win.open(0x100000|0x1000,False,os.getpid()))
            with patch.object(h.Windows,'parent',return_value=(parent,1)), patch.object(h,'expected_context',side_effect=[base,changed]):
                with self.assertRaisesRegex(h.InvocationFailed,'context_changed'):
                    h.invoke(self.fx.evidence,'phase3f-b-test-run',work,'c'*32,0,1,test_script=self.fx.mock_validator)
        cp = self.fx._run_sourced('''read -r native < "/proc/$$/winpid"
token="$("$HOST_PYTHON" -E -s -B "$SCRIPT_DIR/host_validator_invocation.py" --parent-pid "$native" --parent-token)"
"$HOST_PYTHON" -E -s -B "$SCRIPT_DIR/host_validator_invocation.py" --parent-pid "$native" --parent-creation "$((token+1))" --evidence "$EVIDENCE_DIR" --workspace "$HOST_VALIDATOR_DIR" --run "$RUN_ID" --request aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa || true
''')
        self.assertIn('parent_creation', cp.stdout)
        self.assertFalse((self.fx.validator_dir/'CLAIM').exists())

    def test_h4_normal_exit_cannot_leave_writer(self):
        code = 'import subprocess,sys;subprocess.Popen([sys.executable,"-I","-c","import time;time.sleep(8)"],stdout=sys.stdout,stderr=sys.stderr)'
        with self.assertRaisesRegex(h.InvocationFailed,'remaining_writer'):
            self._capture(code)

    def test_h3_saved_capture_substitution_rejected(self):
        real_digest = h.digest
        def substituted(path):
            if path.name == 'VALIDATOR_STDOUT.txt':
                return '0'*64
            return real_digest(path)
        with patch.object(h, 'digest', substituted):
            with self.assertRaisesRegex(h.InvocationFailed, 'capture_hash'):
                self._capture('print("complete but replaced")')

    def test_h5_external_record_failure_and_write_guard(self):
        evidence, context = self._sealed_fixture()
        before = snapshot(evidence)
        cp = self.fx._run_sourced(context + '''HOST_EVIDENCE_PHASE=SEALED
write_host_package_incomplete_marker() { return 1; }
trap on_host_exit EXIT
printf 'forbidden' | write_evidence_file_atomic "$EVIDENCE_DIR/BUILD_EXIT_CODE.txt" || true
exit 0
''')
        self.assertNotEqual(cp.returncode, 0)
        after = snapshot(evidence)
        audit_inventory('external_record_failure',before,after)
        self.assertEqual(after, before)

    def test_h6_record_other_field_substitution_rejected(self):
        cp = self.fx._run_sourced('''invoke_host_preliminary_validator
sed -i 's/record_owner=host/record_owner=forged/' "$VALIDATOR_RESULT_PATH"
verify_host_validator_result_bindings || true
printf 'REASON=%s\\n' "$VALIDATOR_ERROR_REASON"
''')
        self.assertIn('REASON=validator_result_fields_mismatch', cp.stdout)

    def test_h4_native_owner_loss_and_bash_loss(self):
        evidence, context = self._sealed_fixture()
        for target in ('adapter', 'bash'):
            meta = self.fx.workspace / (target + '-tree.json')
            child_source = 'import time;time.sleep(12)'
            self.fx.mock_validator.write_text('import os,sys,json,subprocess,time\n'
                + f'p=subprocess.Popen([sys.executable,"-I","-c",{child_source!r}])\n'
                + f'open({str(meta)!r},"w").write(json.dumps([os.getpid(),os.getppid(),p.pid]))\n'
                + 'time.sleep(12)\n', encoding='utf-8')
            before = snapshot(evidence)
            anchor = self.fx.workspace / (target + '-bash-native.pid')
            body = self.fx._source_prelude() + context + f'''
HOST_EVIDENCE_PHASE=VALIDATING
trap on_host_exit EXIT
read -r origin_native < "/proc/$$/winpid"
printf '%s' "$origin_native" > {shlex.quote(str(anchor))}
invoke_host_preliminary_validator
'''
            p = subprocess.Popen([_find_bash(), '-c', body], cwd=h.SCRIPTS,
                env=self.fx._bash_env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            handles = []
            try:
                until = time.monotonic()+8
                while not meta.exists() and p.poll() is None and time.monotonic()<until:
                    time.sleep(.02)
                self.assertTrue(meta.exists())
                child_pid, adapter_pid, grand_pid = json.loads(meta.read_text())
                for pid in (adapter_pid, child_pid, grand_pid):
                    handle = self.win.check(self.win.open(0x100000|0x1000|1,False,pid))
                    self.assertEqual(Path(self.win.identity(handle)[0]), Path(sys.executable))
                    handles.append(handle)
                # Git/bin's launcher handle need not be the actual executing Bash.
                # Use the same explicit native anchor as production, never getppid.
                bash_pid = int(anchor.read_text())
                bash_handle = self.win.check(self.win.open(0x100000|0x1000|1,False,bash_pid))
                self.assertEqual(Path(self.win.identity(bash_handle)[0]).name.lower(), 'bash.exe')
                handles.append(bash_handle)
                print(f'H4 owned launcher={p.pid} actual_bash={bash_pid} adapter={adapter_pid} child={child_pid} descendant={grand_pid}',flush=True)
                self.win.check(self.win.stop(handles[0] if target=='adapter' else bash_handle, 96))
                out, err = p.communicate(timeout=10)
                self.assertNotEqual(p.returncode,0,(out,err))
                for handle in handles:
                    self.assertEqual(self.win.wait(handle,5000),0)
                after = snapshot(evidence)
                audit_inventory('native_'+target+'_loss',before,after)
                self.assertEqual(after,before)
                print('H4 real native '+target+' loss: owned adapter/child/descendant stopped; evidence unchanged',flush=True)
            finally:
                if p.poll() is None:
                    p.terminate();p.communicate(timeout=10)
                for handle in handles:
                    stopped=self.win.wait(handle,6000)
                    self.win.close(handle)
                    self.assertEqual(stopped,0,'owned process residual; stop')


    def test_r1_deadline_boundary_is_strict(self):
        from types import SimpleNamespace
        class Buffer(io.StringIO):
            def reconfigure(self, **kwargs): pass
        capture=h.Capture(0,'a'*64,'b'*64,123,'python.exe -E -s -B validator.py',10.0)
        observation=SimpleNamespace(structural_status='PASS',error_count=0)
        argv=['adapter','--parent-pid','1','--parent-creation','1','--workspace',str(self.fx.workspace),
              '--evidence',str(self.fx.evidence),'--run','phase3f-b-test-run','--request','d'*32]
        for now, accepted in ((9.999,True),(10.0,False),(10.001,False)):
            with self.subTest(now=now), patch.object(h.time,'monotonic',return_value=now):
                if accepted:
                    h.before_deadline(10.0)
                else:
                    with self.assertRaisesRegex(h.InvocationFailed,'timeout'):
                        h.before_deadline(10.0)
                # Even a completed capture/consumer PASS must pass final admission.
                out=Buffer()
                with patch.object(sys,'argv',argv), patch.object(h,'invoke',return_value=(capture,observation)), redirect_stdout(out):
                    rc=h.main()
                self.assertEqual(rc,0 if accepted else 2)
                self.assertEqual(out.getvalue().split('|')[1],'PASS' if accepted else 'ABSENT')

    def test_r1_late_valid_frame_never_admitted(self):
        work = self.fx.workspace/'late';work.mkdir()
        request = 'd'*32
        parent = self.win.check(self.win.open(0x100000|0x1000,False,os.getpid()))
        real_clock, real_wait, spawn = time.monotonic, self.win.wait, self.win.spawn_in_job
        state = {'hp':None, 'late':False}
        def create(*args):
            result=spawn(*args);state['hp']=result[0];return result
        def observed_wait(handle, millis):
            result=real_wait(handle,millis)
            if handle==state['hp'] and result==0:
                state['late']=True
            return result
        def clock():
            return real_clock()+(10000 if state['late'] else 0)
        with patch.object(h,'Windows',return_value=self.win), patch.object(self.win,'parent',return_value=(parent,1)), patch.object(self.win,'spawn_in_job',side_effect=create), patch.object(self.win,'wait',side_effect=observed_wait), patch.object(h.time,'monotonic',side_effect=clock):
            with self.assertRaisesRegex(h.InvocationFailed,'timeout') as rejected:
                h.invoke(self.fx.evidence,'phase3f-b-test-run',work,request,0,1,test_script=self.fx.mock_validator,timeout=2)
        # Independent literal context proves transport itself was a valid PASS.
        sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
        e=self.fx.evidence.resolve()
        expected=h.ExpectedContext(request,'host-preliminary',h.ExpectedBinding(str(e),'phase3f-b-test-run',
            sha(e/'EVIDENCE_MANIFEST.sha256'),sha(e/'WEAVER_FORGE_FINAL_BINDING.txt'),
            sha(self.fx.mock_validator),'rc6.5',sha(h.REGISTER)))
        raw=(work/'VALIDATOR_STDOUT.txt').read_bytes()
        observed_full = h.consume_stdout('framed-json-full-v1', raw, expected, 0)
        self.assertEqual(observed_full.structural_status, 'PASS')
        self.assertEqual(observed_full.validator_status, 'PASS')
        class Buffer(io.StringIO):
            def reconfigure(self, **kwargs): pass
        out=Buffer()
        argv=['adapter','--parent-pid','1','--parent-creation','1','--workspace',str(work),
              '--evidence',str(e),'--run','phase3f-b-test-run','--request',request]
        with patch.object(sys,'argv',argv), patch.object(h,'invoke',side_effect=rejected.exception), redirect_stdout(out):
            rc=h.main()
        self.assertEqual(rc,2)  # Host requires adapter exit0 AND status PASS
        self.assertEqual(out.getvalue().split('|')[1],'ABSENT')
        print('R1: actual valid PASS/exit0 rejected after late completion observation; control exit2/ABSENT',flush=True)

    def test_r1_timely_exit_survives_grace_past_wall_deadline(self):
        # Grace must not convert an in-time exit into timeout. The clock jumps
        # only once descendant reap starts, by more than the wall budget and
        # less than the grace cap. A late exit is not given this credit.
        work = self.fx.workspace/'grace-credit'
        work.mkdir()
        request = 'c'*32
        parent = self.win.check(self.win.open(0x100000|0x1000, False, os.getpid()))
        real_clock, real_active = time.monotonic, self.win.active
        state = {'grace': False}
        def active(job):
            state['grace'] = True
            return real_active(job)
        def clock():
            return real_clock() + (4.0 if state['grace'] else 0.0)
        try:
            with patch.object(h, 'Windows', return_value=self.win), patch.object(self.win, 'parent', return_value=(parent, 1)), patch.object(self.win, 'active', side_effect=active), patch.object(h.time, 'monotonic', side_effect=clock):
                captured, observation = h.invoke(
                    self.fx.evidence, 'phase3f-b-test-run', work, request, 0, 1,
                    test_script=self.fx.mock_validator, timeout=2)
                # h.time is the grace-shifted clock. It is past the 2s wall budget
                # and still before the grace-adjusted admission deadline.
                self.assertGreater(h.time.monotonic() - real_clock(), 3.0)
                self.assertLess(h.time.monotonic(), captured.deadline)
                self.assertEqual(observation.structural_status, 'PASS')
                self.assertEqual(observation.error_count, 0)
                self.assertEqual(captured.process_exit, 0)
                class Buffer(io.StringIO):
                    def reconfigure(self, **kwargs): pass
                out = Buffer()
                argv = ['adapter', '--parent-pid', '1', '--parent-creation', '1', '--workspace', str(work),
                        '--evidence', str(self.fx.evidence.resolve()), '--run', 'phase3f-b-test-run', '--request', request]
                with patch.object(sys, 'argv', argv), patch.object(h, 'invoke', return_value=(captured, observation)), redirect_stdout(out):
                    rc = h.main()
            self.assertEqual(rc, 0, out.getvalue())
            self.assertEqual(out.getvalue().split('|')[1], 'PASS')
            print('R1: in-time PASS remains admitted when grace clock passes the original wall deadline', flush=True)
        finally:
            self.win.close(parent)

    @contextmanager
    def _repair_running_tree(self):
        evidence,context=self._sealed_fixture()
        before=snapshot(evidence)
        meta=self.fx.workspace/'repair-tree.json'
        msys=self.fx.workspace/'repair-bash.pid'
        self.fx.mock_validator.write_text('import os,sys,json,subprocess,time\n'
            + 'p=subprocess.Popen([sys.executable,"-I","-c","import time;time.sleep(15)"])\n'
            + f'open({str(meta)!r},"w").write(json.dumps([os.getpid(),os.getppid(),p.pid]))\n'
            + 'time.sleep(15)\n',encoding='utf-8')
        script=self.fx._source_prelude()+context+f'''HOST_EVIDENCE_PHASE=VALIDATING
printf '%s' "$$" > {shlex.quote(str(msys))}
trap on_host_term TERM
write_host_package_incomplete_marker() {{ return 1; }}
invoke_host_preliminary_validator || true
exit 1
'''
        p=subprocess.Popen([_find_bash(),'-c',script],cwd=h.SCRIPTS,env=self.fx._bash_env(),stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        handles=[];owner=None;root=None
        try:
            until=time.monotonic()+8
            while not meta.exists() and p.poll() is None and time.monotonic()<until:
                time.sleep(.02)
            self.assertTrue(meta.exists(),'controlled tree did not start')
            child,adapter,grand=json.loads(meta.read_text())
            owner_paths=list(self.fx.validator_dir.rglob('OWNER.json'))
            self.assertEqual(len(owner_paths),1)
            work=owner_paths[0].parent
            owner=json.loads(owner_paths[0].read_text())
            self.assertEqual(owner['pid'],adapter)
            for pid in (adapter,child,grand):
                handle=self.win.check(self.win.open(0x100000|0x1000,False,pid))
                self.assertEqual(Path(self.win.identity(handle)[0]),Path(sys.executable))
                handles.append(handle)
            self.assertEqual(self.win.identity(handles[0])[1],owner['creation'])
            root,_=self.win.parent(owner['parent_pid'],owner['parent_creation'])
            yield p,work,owner,handles,msys,evidence,before
        finally:
            if p.poll() is None:
                if owner:
                    try:
                        h.cancel_owned(work,owner['request'],owner['parent_pid'],owner['parent_creation'])
                    except (h.InvocationFailed,OSError):
                        pass  # fallback only to our verified native Bash handle
                if root and self.win.wait(root,0)==258:
                    self.win.check(self.win.stop(root,97))
                elif not root:
                    p.terminate()  # retained handle of exactly our own launcher
            p.communicate(timeout=10)
            for handle in handles:
                stopped=self.win.wait(handle,5000);self.win.close(handle)
                self.assertEqual(stopped,0,'owned process residual')
            if root:
                self.assertEqual(self.win.wait(root,5000),0)
                self.win.close(root)

    def test_r2_unwritable_stop_path_still_reaps_tree(self):
        with self._repair_running_tree() as (p,work,owner,handles,msys,evidence,before):
            (work/'STOP').mkdir()
            with self.assertRaises(OSError):
                (work/'STOP').write_bytes(b'STOP')
            self.assertEqual(self.win.wait(handles[1],0),258,'child must still be active before signal')
            cp=subprocess.run([_find_bash(),'-c','kill -TERM "$1"','--',msys.read_text()],capture_output=True,timeout=5)
            self.assertEqual(cp.returncode,0)
            out,err=p.communicate(timeout=10)
            self.assertEqual(p.returncode,143,(out,err))
            self.assertIn(b'OWNED_TREE_STOPPED',out)
            for handle in handles:self.assertEqual(self.win.wait(handle,0),0)
            after=snapshot(evidence);self.assertEqual(after,before)
            audit_inventory('R2_STOP_unwritable_and_marker_failure',before,after)
            print('R2: STOP cannot be written; native owner + child + descendant stopped; no Bash wait',flush=True)

    def test_r2_unconfirmed_reap_and_wrong_owner_are_not_success(self):
        with self._repair_running_tree() as (p,work,owner,handles,msys,evidence,before):
            wrong=self.fx.workspace/'wrong-owner';wrong.mkdir()
            (wrong/'CLAIM').write_text(owner['request'],encoding='ascii')
            invalid=dict(owner,creation=owner['creation']+1)
            (wrong/'OWNER.json').write_text(json.dumps(invalid),encoding='utf-8')
            with patch.object(self.win,'stop_job') as stop:
                with self.assertRaisesRegex(h.InvocationFailed,'cancel_owner_identity'):
                    h.cancel_owned(wrong,owner['request'],owner['parent_pid'],owner['parent_creation'],win=self.win)
                stop.assert_not_called()
            original_open,original_wait=self.win.open,self.win.wait
            state={'owner':None}
            def opened(access,inherit,pid):
                result=original_open(access,inherit,pid)
                if pid==owner['pid']:state['owner']=result
                return result
            def unconfirmed(handle,millis):
                if handle==state['owner'] and millis>0:return 258
                return original_wait(handle,millis)
            with patch.object(self.win,'open',side_effect=opened), patch.object(self.win,'wait',side_effect=unconfirmed):
                with self.assertRaisesRegex(h.InvocationFailed,'cancel_reap_unconfirmed'):
                    h.cancel_owned(work,owner['request'],owner['parent_pid'],owner['parent_creation'],win=self.win)
            p.communicate(timeout=10)
            self.assertNotEqual(p.returncode,0)
            for handle in handles:self.assertEqual(self.win.wait(handle,5000),0)
            self.assertEqual(snapshot(evidence),before)
            print('R2: wrong native creation identity refused; injected unconfirmed wait refused; actual tree stopped',flush=True)

    def test_r2_cancel_failure_remains_nonzero_and_parent_guard_reaps(self):
        with self._repair_running_tree() as (p,work,owner,handles,msys,evidence,before):
            # Force the real cancellation client to refuse identity, not kill a
            # questionable PID. Parent exit must still trigger the existing guard.
            (work/'OWNER.json').write_text(json.dumps(dict(owner,creation=owner['creation']+1)),encoding='utf-8')
            cp=subprocess.run([_find_bash(),'-c','kill -TERM "$1"','--',msys.read_text()],capture_output=True,timeout=5)
            self.assertEqual(cp.returncode,0)
            out,err=p.communicate(timeout=10)
            self.assertEqual(p.returncode,143,(out,err))
            self.assertIn(b'cancellation/reap unconfirmed',err)
            self.assertNotIn(b'OWNED_TREE_STOPPED',out)
            for handle in handles:self.assertEqual(self.win.wait(handle,5000),0)
            self.assertEqual(snapshot(evidence),before)
            print('R2: real cancel refusal -> nonzero parent exit -> native parent guard reaped tree',flush=True)

    def test_r2_missing_job_stops_verified_owner_but_cannot_confirm_success(self):
        with self._repair_running_tree() as (p,work,owner,handles,msys,evidence,before):
            # Simulate unavailable job observation with an otherwise valid owner.
            # Owner stop must still happen; sole-handle close kills its real tree.
            with patch.object(self.win,'open_job',return_value=None):
                with self.assertRaisesRegex(h.InvocationFailed,'cancel_reap_unconfirmed'):
                    h.cancel_owned(work,owner['request'],owner['parent_pid'],owner['parent_creation'],win=self.win)
            p.communicate(timeout=10)
            self.assertNotEqual(p.returncode,0)
            for handle in handles:self.assertEqual(self.win.wait(handle,5000),0)
            self.assertEqual(snapshot(evidence),before)
            print('R2: missing job observation still stops verified owner; actual tree stopped; confirmation refused',flush=True)

    def test_r2_job_collision_is_never_terminated(self):
        request='e'*32
        job=self.win.check(self.win.create(None,h.job_name(request)))
        parent=self.win.check(self.win.open(0x100000|0x1000,False,os.getpid()))
        work=self.fx.workspace/'collision';work.mkdir()
        try:
            with patch.object(self.win,'stop_job') as stop:
                with self.assertRaisesRegex(h.InvocationFailed,'job_collision'):
                    h.capture([sys.executable,'-I','-c','pass'],work,parent,self.win,timeout=2,owner_context=(request,0,1))
                stop.assert_not_called()
            self.assertEqual(self.win.active(job),0)
            self.assertFalse((work/'OWNER.json').exists())
        finally:
            self.win.close(parent);self.win.close(job)

    def test_r3_record_roundtrips_actual_windows_argv(self):
        actual=self.fx.workspace/'actual-argv.json'
        directory=self.fx.workspace/"argv space & 'literal' 日本語";directory.mkdir()
        script=directory/'validator spaced.py'
        prefix=f'import sys,json\nopen({str(actual)!r},"w",encoding="utf-8").write(json.dumps(sys.orig_argv))\n'
        script.write_text(prefix+self.fx.mock_validator.read_text(encoding='utf-8'),encoding='utf-8')
        before=snapshot(self.fx.evidence)
        cp=self.fx._run_sourced(f'VALIDATOR_SCRIPT={shlex.quote(script.as_posix())}\ninvoke_host_preliminary_validator\nevaluate_host_automated_structural_gate\n')
        self.assertEqual(cp.returncode,0,cp.stderr+cp.stdout)
        result=self.fx._result_path()
        command=gate._read_kv(result,'validator_command')
        import ctypes as C
        from ctypes import wintypes as W
        decode=C.WinDLL('shell32').CommandLineToArgvW
        decode.argtypes=[W.LPCWSTR,C.POINTER(C.c_int)];decode.restype=C.POINTER(W.LPWSTR)
        argc=C.c_int();ptr=decode(command,C.byref(argc));self.assertTrue(ptr)
        try:decoded=[ptr[i] for i in range(argc.value)]
        finally:
            free=C.WinDLL('kernel32').LocalFree;free.argtypes=[C.c_void_p];free.restype=C.c_void_p
            free(C.cast(ptr,C.c_void_p))
        observed=json.loads(actual.read_text(encoding='utf-8'))
        request=(result.parent/'CLAIM').read_text(encoding='ascii')
        expected=[sys.executable,'-E','-s','-B',str(script.resolve()),'--host-preliminary',str(self.fx.evidence.resolve()),
                  '--result-format','framed-json-full-v1','--result-request-id',request]
        self.assertEqual(decoded,expected)
        self.assertEqual(observed,expected)
        self.assertEqual(gate._result_keys(result),list(gate.EXACT_VALIDATOR_RESULT_FIELDS))
        self.assertEqual(gate._read_kv(result,'record_owner'),'host')
        self.assertEqual(snapshot(self.fx.evidence),before)
        self.fx._assert_no_prohibited()
        # Drop only the new private command field after a genuine successful
        # invocation. A legacy/truncated control line must not open the gate.
        real=shlex.quote(Path(sys.executable).as_posix())
        body=f'''managed_without_command() {{
  if [[ " $* " == *' --workspace '* ]]; then
    local line rc a b c d e rest
    line="$({real} "$@")"; rc=$?
    IFS='|' read -r a b c d e rest <<< "$line"
    printf '%s|%s|%s|%s|%s\\n' "$a" "$b" "$c" "$d" "$e"
    return "$rc"
  fi
  {real} "$@"
}}
HOST_PYTHON=managed_without_command
VALIDATOR_SCRIPT={shlex.quote(script.as_posix())}
if invoke_host_preliminary_validator; then exit 91; fi
printf 'BOUND=%s\\n' "$HOST_BOUND_OBSERVATION"
'''
        missing=self.fx._run_sourced(body)
        self.assertEqual(missing.returncode,0,missing.stderr+missing.stdout)
        self.assertIn('BOUND=no',missing.stdout)
        self.assertEqual(snapshot(self.fx.evidence),before)
        self.fx._assert_no_prohibited()
        print('R3: independent CommandLineToArgvW == actual sys.orig_argv == literal expected argv; exact21; missing command rejected',flush=True)

    def _query_handle(self, pid):
        handle = self.win.open(0x100000 | 0x1000, False, pid)
        if not handle:
            return None
        self.addCleanup(lambda: self.win.close(handle))
        return handle

    def _assert_signaled(self, pid):
        handle = self._query_handle(pid)
        if handle is not None:
            self.assertEqual(self.win.wait(handle, 0), 0, pid)

    def _bash_limited(self, body, timeout):
        script = self.fx._source_prelude() + '\n' + body
        return subprocess.run(
            [_find_bash(), '-c', script], cwd=h.SCRIPTS, env=self.fx._bash_env(),
            capture_output=True, text=True, encoding='utf-8', errors='replace', timeout=timeout)

    def test_bound_nonreturning_cancel_then_recovery_confirms(self):
        # The first worker sleeps before any Win32 stop. That sleep stands in
        # for a call that does not return. It is not a stuck kernel.
        with self._repair_running_tree() as (p, work, owner, handles, msys, evidence, before):
            unrelated = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'])
            unrelated_handle = self.win.check(self.win.open(0x100000 | 0x1000, False, unrelated.pid))
            try:
                started = time.monotonic()
                confirmed = h.bounded_stop(
                    work, owner['request'], owner['parent_pid'], owner['parent_creation'],
                    hang_first=True, cancel_outer=1, recovery_outer=8)
                elapsed = time.monotonic() - started
                self.assertTrue(confirmed)
                self.assertLess(elapsed, 15, elapsed)
                for handle in handles:
                    self.assertEqual(self.win.wait(handle, 0), 0)
                self.assertEqual(self.win.wait(unrelated_handle, 0), 258)
                self.assertEqual(snapshot(evidence), before)
                # The shell is still in its own bounded wait. Let it observe the
                # adapter exit itself. Cleanup must not TerminateProcess a
                # query-only parent handle.
                out, err = p.communicate(timeout=20)
                self.assertNotEqual(p.returncode, 0, (out, err))
                self.assertNotIn(b'GATE=yes', out)
                print(f'bound: hung cancel killed; recovery confirmed; elapsed={elapsed:.2f}s', flush=True)
            finally:
                self.win.close(unrelated_handle)
                unrelated.kill()
                unrelated.wait(timeout=5)

    def test_bound_unconfirmed_stop_leaves_unrelated_alive(self):
        unrelated = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'])
        unrelated_handle = self.win.check(self.win.open(0x100000 | 0x1000, False, unrelated.pid))
        work = self.fx.workspace / 'no-owner'
        work.mkdir()
        try:
            started = time.monotonic()
            with self.assertRaisesRegex(h.InvocationFailed, 'cancel_reap_unconfirmed'):
                h.bounded_stop(work, 'a' * 32, os.getpid(), 1, hang_first=True, cancel_outer=1, recovery_outer=1)
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 12, elapsed)
            self.assertEqual(self.win.wait(unrelated_handle, 0), 258)
            print(f'bound: missing owner stayed unconfirmed; elapsed={elapsed:.2f}s', flush=True)
        finally:
            self.win.close(unrelated_handle)
            unrelated.kill()
            unrelated.wait(timeout=5)

    def test_shell_bound_wait_returns_for_timer_or_target(self):
        body = r'''
now() { "${HOST_PYTHON}" -E -s -B -c 'import time; print(time.monotonic())'; }
t0=$(now)
sleep 30 &
slow=$!
if host_bound_wait "${slow}" 1; then echo BOUND_UNEXPECTED; else echo BOUND_HIT; fi
kill "${slow}" 2>/dev/null || true
wait "${slow}" 2>/dev/null || true
"${HOST_PYTHON}" -E -s -B -c 'import time; time.sleep(0.2)' &
quick=$!
if host_bound_wait "${quick}" 5; then
  printf 'QUICK_OK STATUS=%s\n' "${HOST_BOUND_WAIT_STATUS}"
else
  echo QUICK_MISS
fi
t1=$(now)
"${HOST_PYTHON}" -E -s -B -c 'import sys; print("ELAPSED", float(sys.argv[2])-float(sys.argv[1]))' "$t0" "$t1"
'''
        cp = self._bash_limited(body, 20)
        self.assertEqual(cp.returncode, 0, cp.stderr + cp.stdout)
        self.assertIn('BOUND_HIT', cp.stdout)
        self.assertIn('QUICK_OK STATUS=0', cp.stdout)
        elapsed = float(cp.stdout.split('ELAPSED', 1)[1].split()[0])
        self.assertLess(elapsed, 12, cp.stdout)
        print(f'shell wait: timer won, quick target won; elapsed={elapsed:.2f}s', flush=True)

    def test_shell_stop_controller_is_killed_when_it_does_not_return(self):
        hang = self.fx.workspace / 'controller.pid'
        unrelated = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'])
        unrelated_handle = self.win.check(self.win.open(0x100000 | 0x1000, False, unrelated.pid))
        body = f'''
real_py="${{HOST_PYTHON}}"
hang_controller() {{
  if [[ " $* " == *" --bounded-stop "* ]]; then
    printf '%s\\n' "${{BASHPID}}" > {shlex.quote(hang.as_posix())}
    sleep 30
    return 0
  fi
  "${{real_py}}" "$@"
}}
HOST_PYTHON=hang_controller
HOST_STOP_BOUND_SECONDS=1
HOST_NATIVE_PARENT_PID=1
HOST_NATIVE_PARENT_CREATION=1
VALIDATOR_REQUEST_ID=0123456789abcdef0123456789abcdef
t0=$("${{real_py}}" -E -s -B -c 'import time; print(time.monotonic())')
if host_bounded_stop; then echo STOP_CONFIRMED; else echo STOP_UNCONFIRMED; fi
t1=$("${{real_py}}" -E -s -B -c 'import time; print(time.monotonic())')
"${{real_py}}" -E -s -B -c 'import sys; print("ELAPSED", float(sys.argv[2])-float(sys.argv[1]))' "$t0" "$t1"
'''
        try:
            cp = self._bash_limited(body, 45)
            self.assertEqual(cp.returncode, 0, cp.stderr + cp.stdout)
            self.assertIn('STOP_UNCONFIRMED', cp.stdout)
            self.assertNotIn('STOP_CONFIRMED', cp.stdout)
            self.assertNotIn('OWNED_TREE_STOPPED', cp.stdout)
            elapsed = float(cp.stdout.split('ELAPSED', 1)[1].split()[0])
            self.assertLess(elapsed, 12, cp.stdout)
            self.assertTrue(hang.exists(), cp.stdout)
            self._assert_signaled(int(hang.read_text().strip()))
            self.assertEqual(self.win.wait(unrelated_handle, 0), 258)
            print(f'shell controller: non-returning stop killed unconfirmed; elapsed={elapsed:.2f}s', flush=True)
        finally:
            self.win.close(unrelated_handle)
            unrelated.kill()
            unrelated.wait(timeout=5)

    def test_shell_adapter_bound_reaps_sleeping_tree_without_opening_gate(self):
        evidence, context = self._sealed_fixture()
        before = snapshot(evidence)
        meta = self.fx.workspace / 'adapter-bound.json'
        self.fx.mock_validator.write_text(
            'import os, sys, json, subprocess, time\n'
            'child = subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(60)"])\n'
            f'open({str(meta)!r}, "w").write(json.dumps([os.getpid(), child.pid]))\n'
            'time.sleep(60)\n', encoding='utf-8')
        unrelated = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'])
        unrelated_handle = self.win.check(self.win.open(0x100000 | 0x1000, False, unrelated.pid))
        body = context + f'''
VALIDATOR_SCRIPT={shlex.quote(self.fx.mock_validator.as_posix())}
HOST_ADAPTER_BOUND_SECONDS=6
HOST_EVIDENCE_PHASE=VALIDATING
t0=$("${{HOST_PYTHON}}" -E -s -B -c 'import time; print(time.monotonic())')
invoke_host_preliminary_validator || true
evaluate_host_automated_structural_gate || true
t1=$("${{HOST_PYTHON}}" -E -s -B -c 'import time; print(time.monotonic())')
"${{HOST_PYTHON}}" -E -s -B -c 'import sys; print("ELAPSED", float(sys.argv[2])-float(sys.argv[1]))' "$t0" "$t1"
printf 'GATE=%s\\n' "$HOST_VALIDATOR_GATE_OK"
'''
        try:
            cp = self._bash_limited(body, 60)
            self.assertEqual(cp.returncode, 0, cp.stderr + cp.stdout)
            elapsed = float(cp.stdout.split('ELAPSED', 1)[1].split()[0])
            self.assertLess(elapsed, 22, (elapsed, cp.stderr, cp.stdout))
            self.assertIn('validator adapter exceeded the outer monotonic bound', cp.stderr)
            self.assertIn('OWNED_TREE_STOPPED', cp.stdout)
            self.assertIn('GATE=no', cp.stdout)
            self.assertNotIn('GATE=yes', cp.stdout)
            self.assertTrue(meta.exists(), cp.stderr + cp.stdout)
            owners = list(self.fx.validator_dir.rglob('OWNER.json'))
            self.assertEqual(len(owners), 1)
            owner = json.loads(owners[0].read_text(encoding='utf-8'))
            for pid in (owner['pid'], *json.loads(meta.read_text(encoding='utf-8'))):
                self._assert_signaled(pid)
            self.assertEqual(self.win.wait(unrelated_handle, 0), 258)
            self.assertEqual(snapshot(evidence), before)
            self.fx._assert_no_prohibited()
            print(f'shell adapter: sleeping tree reaped without gate; elapsed={elapsed:.2f}s', flush=True)
        finally:
            self.win.close(unrelated_handle)
            unrelated.kill()
            unrelated.wait(timeout=5)

    def test_shell_unknown_state_keeps_the_monotonic_bound(self) -> None:
        shell = Path(__file__).resolve().parents[1] / 'run_witness_narrow_build.sh'
        text = shell.read_text(encoding='utf-8')
        start = text.index('host_pid_finished() {')
        chunk = text[start:text.index('\nhost_reap_pid()', start)]
        helper = text[text.index('host_job_has_exited() {'):start]
        self.assertNotIn('-z "${state}"', chunk)
        self.assertIn('host_job_has_exited "${pid}"', chunk)
        self.assertIn('kill -0 "${pid}" 2>/dev/null || return 1', chunk)
        self.assertIn('No such process', chunk)
        self.assertIn('Operation not permitted', chunk)
        self.assertIn('host_pid_was_seen_alive "${pid}"', chunk)
        self.assertIn(
            'before it is signalable',
            text[text.index('# Seen-alive is recorded'):start],
        )
        # Command substitution drops exit 0 on this Git Bash. The listing has
        # to be a current-shell redirect or a normal success is never collected.
        self.assertNotIn('$(jobs', helper)
        self.assertIn('jobs -l >', helper)
        body = r'''
host_status_line_is_zombie $'State:\tZ (zombie)' && echo Z_YES || echo Z_NO
host_status_line_is_zombie $'State:\tZ' && echo ZBARE_YES || echo ZBARE_NO
host_status_line_is_zombie $'State:\tR (running)' && echo R_YES || echo R_NO
host_status_line_is_zombie 'State:' && echo EMPTY_YES || echo EMPTY_NO
host_status_line_is_zombie '' && echo BLANK_YES || echo BLANK_NO
if host_bound_wait '' 30; then echo EMPTY_PID_COLLECTED; else echo EMPTY_PID_BOUNDED; fi
sleep 30 &
live=$!
if host_pid_finished "$live"; then echo LIVE_FINISHED; else echo LIVE_OPEN; fi
if host_bound_wait "$live" 1; then echo LIVE_BOUND_COLLECTED; else echo LIVE_BOUND_HELD; fi
kill "$live" 2>/dev/null || true
wait "$live" 2>/dev/null || true
'''
        cp = self._bash_limited(body, 30)
        self.assertEqual(cp.returncode, 0, cp.stderr + cp.stdout)
        for token in (
            'Z_YES', 'ZBARE_YES', 'R_NO', 'EMPTY_NO', 'BLANK_NO',
            'EMPTY_PID_BOUNDED', 'LIVE_OPEN', 'LIVE_BOUND_HELD',
        ):
            self.assertIn(token, cp.stdout, cp.stdout)
        for absent in (
            'Z_NO', 'R_YES', 'EMPTY_YES', 'BLANK_YES',
            'EMPTY_PID_COLLECTED', 'LIVE_FINISHED', 'LIVE_BOUND_COLLECTED',
        ):
            self.assertNotIn(absent, cp.stdout, cp.stdout)
        print('shell state: empty state and live pid keep the bound', flush=True)

    def test_shell_seen_alive_esrch_collects_and_unseen_stays_bounded(self) -> None:
        body = r'''
sleep 30 &
live=$!
if host_pid_finished "$live"; then echo MARK_FINISHED; else echo MARK_OPEN; fi
kill "$live" 2>/dev/null || true
while kill -0 "$live" 2>/dev/null; do :; done
true
t0=$("${HOST_PYTHON}" -E -s -B -c 'import time; print(time.monotonic())')
if host_bound_wait "$live" 5; then
  printf 'RACE_COLLECTED STATUS=%s\n' "${HOST_BOUND_WAIT_STATUS}"
else
  echo RACE_BOUND
fi
t1=$("${HOST_PYTHON}" -E -s -B -c 'import time; print(time.monotonic())')
"${HOST_PYTHON}" -E -s -B -c 'import sys; print("RACE_ELAPSED", float(sys.argv[2])-float(sys.argv[1]))' "$t0" "$t1"
sleep 0.15 &
gone=$!
while kill -0 "$gone" 2>/dev/null; do :; done
# Show the Done line once so a later jobs -l omits it. This pid was never
# passed to host_pid_finished while alive, so ESRCH must not collect it.
jobs -l >/dev/null || true
if host_bound_wait "$gone" 1; then echo UNSEEN_COLLECTED; else echo UNSEEN_BOUND; fi
if host_pid_finished 2147483646; then echo GHOST_FINISHED; else echo GHOST_OPEN; fi
g0=$("${HOST_PYTHON}" -E -s -B -c 'import time; print(time.monotonic())')
if host_bound_wait 2147483646 1; then echo GHOST_COLLECTED; else echo GHOST_BOUND; fi
g1=$("${HOST_PYTHON}" -E -s -B -c 'import time; print(time.monotonic())')
"${HOST_PYTHON}" -E -s -B -c 'import sys; print("GHOST_ELAPSED", float(sys.argv[2])-float(sys.argv[1]))' "$g0" "$g1"
'''
        cp = self._bash_limited(body, 30)
        self.assertEqual(cp.returncode, 0, cp.stderr + cp.stdout)
        self.assertIn('MARK_OPEN', cp.stdout)
        self.assertNotIn('MARK_FINISHED', cp.stdout)
        self.assertIn('RACE_COLLECTED STATUS=143', cp.stdout)
        self.assertNotIn('RACE_BOUND', cp.stdout)
        race = float(cp.stdout.split('RACE_ELAPSED', 1)[1].split()[0])
        self.assertLess(race, 2, cp.stdout)
        self.assertIn('UNSEEN_BOUND', cp.stdout)
        self.assertNotIn('UNSEEN_COLLECTED', cp.stdout)
        self.assertIn('GHOST_OPEN', cp.stdout)
        self.assertIn('GHOST_BOUND', cp.stdout)
        self.assertNotIn('GHOST_FINISHED', cp.stdout)
        self.assertNotIn('GHOST_COLLECTED', cp.stdout)
        ghost = float(cp.stdout.split('GHOST_ELAPSED', 1)[1].split()[0])
        self.assertGreater(ghost, 0.5, cp.stdout)
        self.assertLess(ghost, 12, cp.stdout)
        print(
            f'shell esrch: seen-alive collected; unseen and ghost stayed bounded; '
            f'race={race:.2f}s ghost={ghost:.2f}s',
            flush=True,
        )


if __name__ == '__main__':
    unittest.main(verbosity=2, failfast=True)

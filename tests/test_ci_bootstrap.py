import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location('bootstrap', Path(__file__).parents[1] / 'scripts/bootstrap-ci.py')
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.config = dict(api_url='http://127.0.0.1:3001/api/v1',
                           gitea_url='https://code.test', callback_url='https://ci.test/authorize',
                           owner='test', application_name='CI', gitea_command=['gitea'],
                           state_dir=str(self.root / 'state'), server_env=str(self.root / 'server/env'),
                           agent_env=str(self.root / 'agent/env'))
        self.api = Mock()
        self.api.create_application.return_value = dict(client_id='test-id', client_secret='test-secret')
        self.factory = Mock(return_value=self.api)
        self.output = io.StringIO()

    def run_bootstrap(self):
        with contextlib.redirect_stdout(self.output):
            b.provision(self.config, self.factory)

    def test_initial_setup_and_repeat_preserve_credentials(self):
        self.run_bootstrap()
        files = [Path(self.config[k]) for k in ['server_env', 'agent_env']]
        files.append(self.root / 'state/credentials.json')
        before = [p.read_bytes() for p in files]
        self.run_bootstrap()
        self.assertEqual(before, [p.read_bytes() for p in files])
        self.api.create_application.assert_called_once()
        for path in files:
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertNotIn('test-secret', self.output.getvalue())

    def test_recover_interrupted_environment_write(self):
        original = b.atomic_write
        def interrupted(path, content):
            if str(path) == self.config['agent_env']:
                raise OSError('interrupted')
            original(path, content)
        with patch.object(b, 'atomic_write', interrupted):
            with self.assertRaises(OSError):
                self.run_bootstrap()
        self.run_bootstrap()
        self.api.create_application.assert_called_once()
        record = json.loads((self.root / 'state/credentials.json').read_text())
        self.assertIn(record['agent_secret'], Path(self.config['agent_env']).read_text())

    def test_adopt_existing_credentials(self):
        b.atomic_write(self.config['server_env'], 'WOODPECKER_GITEA_CLIENT=existing-id\nWOODPECKER_GITEA_SECRET=existing-secret\nWOODPECKER_AGENT_SECRET=existing-agent\n')
        self.run_bootstrap()
        self.factory.assert_not_called()
        self.assertIn('existing-agent', Path(self.config['agent_env']).read_text())

    def test_conflicting_agent_secret_preserves_files(self):
        self.run_bootstrap()
        b.atomic_write(self.config['agent_env'], 'WOODPECKER_AGENT_SECRET=conflict\n')
        before = Path(self.config['server_env']).read_bytes()
        with self.assertRaisesRegex(b.BootstrapError, 'conflict'):
            self.run_bootstrap()
        self.assertEqual(before, Path(self.config['server_env']).read_bytes())
        self.assertIn('conflict', Path(self.config['agent_env']).read_text())

    def test_changed_callback_does_not_rotate(self):
        self.run_bootstrap()
        self.config['callback_url'] = 'https://new.test/authorize'
        with self.assertRaisesRegex(b.BootstrapError, 'configuration changed'):
            self.run_bootstrap()
        self.api.create_application.assert_called_once()

    def test_incomplete_oauth_and_unknown_env_rejected(self):
        for content in ['WOODPECKER_GITEA_CLIENT=partial\n', 'WOODPECKER_HOST=https://wrong.test\n']:
            b.atomic_write(self.config['server_env'], content)
            with self.assertRaises(b.BootstrapError):
                self.run_bootstrap()
        self.factory.assert_not_called()

    def test_symlink_rejected(self):
        target = self.root / 'untouched'
        target.write_text('original')
        Path(self.config['agent_env']).parent.mkdir()
        Path(self.config['agent_env']).symlink_to(target)
        with self.assertRaises(b.BootstrapError):
            self.run_bootstrap()
        self.assertEqual(target.read_text(), 'original')
        self.factory.assert_not_called()

    def test_api_must_be_loopback(self):
        self.config['api_url'] = 'https://remote.test/api/v1'
        with self.assertRaises(b.BootstrapError):
            self.run_bootstrap()
        self.factory.assert_not_called()

    def test_existing_oauth_application_is_not_recreated(self):
        api = b.Gitea(self.config, self.root)
        api.call = Mock(return_value=[{'name': 'CI'}])
        with self.assertRaisesRegex(b.BootstrapError, 'already exists'):
            api.create_application()
        api.call.assert_called_once()

    def test_oauth_pagination_and_callback(self):
        api = b.Gitea(self.config, self.root)
        api.call = Mock(side_effect=[[{'name': 'other'}] * 50, [], dict(client_id='id', client_secret='secret')])
        api.create_application()
        self.assertIn('page=2', api.call.call_args_list[1].args[1])
        self.assertEqual(api.call.call_args.args[2]['redirect_uris'], [self.config['callback_url']])

    def test_token_is_generated_once_with_scope(self):
        api = b.Gitea(self.config, self.root)
        with patch.object(b.subprocess, 'run', return_value=Mock(returncode=0, stdout='scoped-token\n')) as run:
            self.assertEqual(api.access_token(), 'scoped-token')
            self.assertEqual(b.Gitea(self.config, self.root).access_token(), 'scoped-token')
        run.assert_called_once()
        self.assertIn('write:user', run.call_args.args[0])
        self.assertEqual((self.root / 'bootstrap-token').stat().st_mode & 0o777, 0o600)

    def test_redirects_are_disabled(self):
        self.assertIsNone(b.NoRedirect().redirect_request(None, None, 302, '', {}, 'https://remote.test'))


if __name__ == '__main__':
    unittest.main()

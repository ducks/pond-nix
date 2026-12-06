#!/usr/bin/env python3
"""Pond-local CI bootstrap. Never print credential values or HTTP response bodies."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import subprocess
import sys
import tempfile
import time
from urllib import error, parse, request


class BootstrapError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise BootstrapError(message)


def credential(value):
    require(isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9._~+/=-]+', value),
            'Invalid or empty credential; restore the credential files before retrying')
    return value


def read_env(path, allowed):
    path = Path(path)
    require(not path.is_symlink(), 'Credential file must not be a symlink')
    if not path.exists():
        return {}
    values = {}
    for line in path.read_text().splitlines():
        parts = shlex.split(line, comments=True)
        if not parts:
            continue
        require(len(parts) == 1 and '=' in parts[0], 'Unsupported environment file syntax')
        key, value = parts[0].split('=', 1)
        require(key in allowed and key not in values,
                'Unexpected or duplicate environment key; review existing file without replacing it')
        values[key] = credential(value)
    return values


def atomic_write(path, content):
    path = Path(path)
    require(not path.is_symlink(), 'Refusing to replace a symlink')
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.exists() and path.read_text() == content:
        os.chmod(path, 0o600)
        return
    fd, temporary = tempfile.mkstemp(prefix='.' + path.name + '-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Gitea:
    def __init__(self, config, state):
        self.config, self.state = config, state
        self.opener = request.build_opener(request.ProxyHandler({}), NoRedirect())
        self.token = None

    def call(self, method, path, body=None, authenticated=True):
        headers = {'Content-Type': 'application/json'}
        if authenticated:
            headers['Authorization'] = 'token ' + self.access_token()
        req = request.Request(self.config['api_url'] + path,
                              data=None if body is None else json.dumps(body).encode(),
                              headers=headers, method=method)
        try:
            with self.opener.open(req, timeout=10) as response:
                return json.load(response)
        except error.HTTPError as exc:
            raise BootstrapError(f'Gitea API returned HTTP {exc.code}; no credentials were rotated') from None
        except (error.URLError, TimeoutError, ValueError):
            raise BootstrapError('Gitea API unavailable or returned invalid JSON') from None

    def ready(self):
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            try:
                self.call('GET', '/version', authenticated=False)
                return
            except BootstrapError:
                time.sleep(1)
        raise BootstrapError('Gitea did not become ready')

    def access_token(self):
        if self.token:
            return self.token
        path = self.state / 'bootstrap-token'
        require(not path.is_symlink(), 'Bootstrap token must not be a symlink')
        if path.exists():
            self.token = credential(path.read_text().strip())
            return self.token
        command = self.config['gitea_command'] + [
            'admin', 'user', 'generate-access-token', '--username', self.config['owner'],
            '--token-name', 'pond-ci-bootstrap', '--scopes', 'write:user', '--raw']
        result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        require(result.returncode == 0,
                'Could not create scoped bootstrap token; check owner/config or recover an existing pond-ci-bootstrap token')
        self.token = credential(result.stdout.strip())
        atomic_write(path, self.token + '\n')
        return self.token

    def create_application(self):
        # Do not PATCH: Gitea regenerates secrets on application updates.
        for page in range(1, 1001):
            apps = self.call('GET', f'/user/applications/oauth2?limit=50&page={page}')
            require(isinstance(apps, list), 'Unexpected OAuth application list')
            require(not any(app.get('name') == self.config['application_name'] for app in apps),
                    'OAuth application already exists but local secret is missing; restore credentials, not a duplicate application')
            if len(apps) < 50:
                break
        else:
            raise BootstrapError('OAuth application pagination exceeded safe limit')
        app = self.call('POST', '/user/applications/oauth2', {
            'name': self.config['application_name'],
            'redirect_uris': [self.config['callback_url']],
            'confidential_client': True,
            'skip_secondary_authorization': False,
        })
        return {'client_id': credential(app.get('client_id')),
                'client_secret': credential(app.get('client_secret'))}


def validate_config(config):
    url = parse.urlsplit(config['api_url'])
    require(url.scheme == 'http' and url.hostname == '127.0.0.1'
            and url.path == '/api/v1' and not url.username and not url.password
            and not url.query and not url.fragment, 'Bootstrap API must be literal loopback /api/v1')
    for key in ['gitea_url', 'callback_url']:
        url = parse.urlsplit(config[key])
        require(url.scheme == 'https' and url.hostname and not url.username and not url.password
                and not url.query and not url.fragment, 'Public URLs must use HTTPS without embedded credentials')
    require(parse.urlsplit(config['callback_url']).path == '/authorize', 'OAuth callback must end in /authorize')


def provision(config, api_factory=Gitea):
    validate_config(config)
    state = Path(config['state_dir'])
    require(not state.is_symlink(), 'Bootstrap state directory must not be a symlink')
    state.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(state, 0o700)
    require(not (state / 'lock').is_symlink(), 'Bootstrap lock must not be a symlink')
    with (state / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return provision_locked(config, state, api_factory)


def provision_locked(config, state, api_factory):
    server_keys = {'WOODPECKER_GITEA_CLIENT', 'WOODPECKER_GITEA_SECRET', 'WOODPECKER_AGENT_SECRET'}
    server = read_env(config['server_env'], server_keys)
    agent = read_env(config['agent_env'], {'WOODPECKER_AGENT_SECRET'})
    record_path = state / 'credentials.json'
    require(not record_path.is_symlink(), 'Credential record must not be a symlink')
    record = json.loads(record_path.read_text()) if record_path.exists() else {}
    metadata = {key: config[key] for key in ['owner', 'gitea_url', 'callback_url', 'application_name']}
    if record:
        require(record.get('metadata') == metadata, 'Bootstrap configuration changed; migrate OAuth deliberately instead of rotating automatically')
    oauth = record.get('oauth', {})
    if oauth:
        credential(oauth.get('client_id'))
        credential(oauth.get('client_secret'))
    if server.get('WOODPECKER_GITEA_CLIENT') or server.get('WOODPECKER_GITEA_SECRET'):
        require(server.get('WOODPECKER_GITEA_CLIENT') and server.get('WOODPECKER_GITEA_SECRET'),
                'Incomplete existing OAuth pair; restore it before bootstrap')
        existing = {'client_id': server['WOODPECKER_GITEA_CLIENT'], 'client_secret': server['WOODPECKER_GITEA_SECRET']}
        require(not oauth or oauth == existing, 'OAuth credentials conflict; refusing to overwrite')
        oauth = existing
    shared = [credential(value) for value in [record.get('agent_secret'), server.get('WOODPECKER_AGENT_SECRET'), agent.get('WOODPECKER_AGENT_SECRET')] if value]
    require(len(set(shared)) <= 1, 'Server and agent secrets conflict; refusing to rotate')
    shared = shared[0] if shared else secrets.token_hex(32)
    if not oauth:
        api = api_factory(config, state)
        api.ready()
        oauth = api.create_application()
    # Durable recovery copy comes first, so interrupted env-file writes are repairable.
    atomic_write(record_path, json.dumps({'metadata': metadata, 'oauth': oauth, 'agent_secret': shared}) + '\n')
    server = {'WOODPECKER_GITEA_CLIENT': oauth['client_id'], 'WOODPECKER_GITEA_SECRET': oauth['client_secret'], 'WOODPECKER_AGENT_SECRET': shared}
    atomic_write(config['server_env'], ''.join(f'{k}={v}\n' for k, v in server.items()))
    atomic_write(config['agent_env'], f'WOODPECKER_AGENT_SECRET={shared}\n')
    print('CI credentials ready; existing secrets preserved. No credential values printed.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', required=True)
    args = parser.parse_args()
    require(os.geteuid() == 0, 'Run bootstrap as root on the configured host')
    os.umask(0o077)
    config = json.loads(Path(args.config).read_text())
    provision(config)


if __name__ == '__main__':
    try:
        main()
    except (BootstrapError, OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.TimeoutExpired) as exc:
        # OS/JSON/subprocess errors may contain secrets, commands or response data.
        message = str(exc) if isinstance(exc, BootstrapError) else 'Bootstrap failed; inspect file permissions, config and service availability'
        print(message, file=sys.stderr)
        sys.exit(1)

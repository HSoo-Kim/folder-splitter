"""Run the private desktop SFTP scenario against two ephemeral loopback servers (requires asyncssh and bcrypt)."""
import asyncio
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import sys
import tempfile

import asyncssh

HASH_SCRIPT = (
    'PATH=/usr/bin:/bin; export PATH; command -v sha256sum >/dev/null && printf . && '
    'IFS= read -r file && [ -f "$file" ] && [ ! -L "$file" ] && exec sha256sum < "$file"'
)
HASH_EXEC_COMMAND = f"/bin/sh -c '{HASH_SCRIPT}'"
HASH_OUTPUT_RE = re.compile(rb'\A([0-9a-fA-F]{64}) [ *]-\r?\n\Z')
MAX_PATH_BYTES = 4096
TWO_GIB = 2 * 1024 * 1024 * 1024


def _validate_and_map_path(raw, source_root):
    if not raw.startswith(b'/projects/') or not raw.endswith(b'\n'):
        raise ValueError('Expected a fixture path')
    name = raw[1:-1].decode('utf-8')
    if '\\' in name or ':' in name or any(ord(ch) < 32 or 127 <= ord(ch) <= 159 for ch in name):
        raise ValueError('Invalid path')
    current = source_root
    for part in name.split('/'):
        if part in ('', '.', '..'):
            raise ValueError('Invalid segment')
        current /= part
        info = current.lstat()
        if stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ValueError('Links not allowed')
    if not stat.S_ISREG(info.st_mode) or not current.resolve().is_relative_to(source_root.resolve()):
        raise ValueError('Not a fixture file')
    return './' + name, info.st_size


async def _handle_hash_process(process, source_root, ledger_path, active_tasks):
    # Never offer a general shell, even on this temporary loopback server.
    if process.command != HASH_EXEC_COMMAND:
        with (ledger_path.parent / 'rejected-exec.log').open('ab') as rejected:
            rejected.write(b'.')
        process.exit(126)
        return
    task = asyncio.current_task()
    active_tasks.add(task)
    proc = None
    try:
        try:
            await process.stdin.readexactly(MAX_PATH_BYTES + 1)
        except asyncio.IncompleteReadError as eof:
            mapped_path, file_size = _validate_and_map_path(eof.partial, source_root)
        else:
            raise ValueError('Oversized input')

        if mapped_path == './projects/checksums/unavailable.txt':
            process.exit(127)
            return

        sh = shutil.which('sh')
        if not sh:
            raise FileNotFoundError('The server checksum scenario requires sh and sha256sum')
        env = {key: os.environ[key] for key in ('SYSTEMROOT', 'WINDIR') if key in os.environ}
        env.update(LC_ALL='C.UTF-8', PATH=str(Path(sh).parent))
        proc = await asyncio.create_subprocess_exec(
            sh, '-c', HASH_SCRIPT, cwd=source_root, env=env, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        proc.stdin.write((mapped_path + '\n').encode('utf-8'))
        proc.stdin.close()
        process.stdout.write(await proc.stdout.read(1))
        stdout = await proc.stdout.read()
        await proc.wait()
        if mapped_path == './projects/checksums/pending.txt':
            (ledger_path.parent / 'hash-started').touch()
            await asyncio.wait_for(process.wait_closed(), timeout=12)
            return
        match = HASH_OUTPUT_RE.match(stdout)
        if proc.returncode or not match:
            process.exit(proc.returncode or 1)
            return
        with ledger_path.open('ab') as log:
            log.write(str(file_size).encode('ascii') + b' ' + match[1] + b'\n')
        process.stdout.write(stdout * (2 if mapped_path == './projects/checksums/malformed.txt' else 1))
        process.exit(0)
    except (OSError, ValueError, asyncssh.Error) as exc:
        print(f'Checksum fixture: {type(exc).__name__}', flush=True)
        process.exit(1)
    finally:
        active_tasks.discard(task)
        if proc is not None and proc.returncode is None:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
            await proc.wait()


class Login(asyncssh.SSHServer):
    def __init__(self, password, public_keys, connections):
        self.password = password
        self.public_keys = public_keys
        self.connections = connections

    def connection_made(self, conn):
        if self.connections is not None:
            with self.connections.open('ab') as ledger:
                ledger.write(b'.')

    def password_auth_supported(self):
        return True

    def validate_password(self, username, password):
        return username == 'qa' and secrets.compare_digest(password, self.password)

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        return key == self.public_keys.get(username)


class TestFiles(asyncssh.SFTPServer):
    def __init__(self, chan, chroot=None, wire_counts=None, extension_requests=None):
        super().__init__(chan, chroot=chroot)
        self._wire_counts = wire_counts
        self._read_buckets = {}
        self._extension_requests = extension_requests

    def record_extension_request(self, action, path):
        if self._extension_requests is not None and (
            path == b'/extension-filters' or path.startswith(b'/extension-filters/')
        ):
            with self._extension_requests.open('ab') as ledger:
                ledger.write(action + b'\n')

    def realpath(self, path):
        self.record_extension_request(b'realpath', path)
        return super().realpath(path)

    def read(self, file_obj, offset, size):
        data = super().read(file_obj, offset, size)
        if self._wire_counts is not None and data:
            if file_obj not in self._read_buckets:
                path = Path(os.fsdecode(file_obj.name))
                bucket = None
                if '2GiB+' in path.name:
                    bucket = 'large'
                elif (path.name.startswith('.foldersplitter-tmp-') and path.parent.name == 'edits'
                      and os.fstat(file_obj.fileno()).st_size > TWO_GIB):
                    bucket = 'stage'
                self._read_buckets[file_obj] = bucket
            if bucket := self._read_buckets[file_obj]:
                self._wire_counts[bucket] += len(data)
        return data

    def close(self, file_obj):
        self._read_buckets.pop(file_obj, None)
        return super().close(file_obj)

    def fixture_path(self, path):
        # AsyncSSH maps Windows chroots to SFTP notation (/C:/...).
        mapped = os.fsdecode(self.map_path(path))
        if sys.platform == 'win32' and mapped.startswith('/') and mapped[2:3] == ':':
            mapped = mapped[1:]
        return Path(mapped)

    async def scandir(self, path):
        self.record_extension_request(b'list', path)
        if (self.fixture_path(path) / '.qa-deny-listing').is_file():
            raise asyncssh.SFTPPermissionDenied('Listing temporarily denied by fixture')
        if path == b'/projects/catalog/batch/csv':
            attrs = asyncssh.SFTPAttrs(permissions=0o100644, size=0, mtime=1700000000)
            for i in range(50010):
                yield asyncssh.SFTPName(filename=f'sample-{i:05}.csv'.encode(), attrs=attrs)
        else:
            async for entry in super().scandir(path):
                yield entry
            if path == b'/projects/file-actions/unsafe':
                yield asyncssh.SFTPName(filename=b'link', attrs=asyncssh.SFTPAttrs(permissions=0o120777, size=1, mtime=1700000000))

    def setstat(self, path, attrs):
        result = super().setstat(path, attrs)
        if path.startswith(b'/projects/edits/guarded/.foldersplitter-tmp-'):
            if attrs.permissions is None or attrs.permissions & 0o777 != 0o600:
                raise asyncssh.SFTPPermissionDenied('Staging mode must match the private original')
            self.prepared = Path(os.fsdecode(path)).name
        return result

    async def write(self, file_obj, offset, data):
        # Simulate a delayed remote acknowledgement only for the dedicated 8 MiB transfer.
        target = Path(os.fsdecode(file_obj.name))
        if target.parent.name == 'source':
            await asyncio.sleep(0.005)
        if target.parent.name == 'guarded' and offset == 0:
            if target.name != getattr(self, 'prepared', None):
                raise asyncssh.SFTPPermissionDenied('Data arrived before SETSTAT')
            if data.startswith(b'damage:'):
                # Acknowledge all bytes but store the wrong content at the same size.
                data = b'!' + data[1:]
        return super().write(file_obj, offset, data)

    def posix_rename(self, oldpath, newpath):
        if newpath.startswith(b'/projects/edits/commit-'):
            marker = self.fixture_path(newpath + b'.drop')
            if marker.exists():
                when = marker.read_text()
                marker.unlink()
                if when == 'after':
                    super().posix_rename(oldpath, newpath)
                self.channel.get_connection().abort()
                return
        if newpath.endswith(b'/no-replace.py'):
            raise asyncssh.SFTPOpUnsupported('Atomic replacement not supported')
        return super().posix_rename(oldpath, newpath)

    def stat(self, path):
        self.record_extension_request(b'stat', path)
        if path == b'/.qa-disconnect':
            self.channel.get_connection().abort()
        if path == b'/projects/edits/guarded/file.txt':
            # NTFS alone can't represent POSIX owner-only read/write mode.
            attrs = asyncssh.SFTPAttrs.from_local(super().stat(path))
            attrs.permissions = 0o100600
            return attrs
        return super().stat(path)

    lstat = stat


async def main():
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        password = secrets.token_hex(24)
        passphrase = secrets.token_hex(24)
        key = asyncssh.generate_private_key('ssh-ed25519')
        key.write_private_key(root / 'test.key')
        encrypted_key = asyncssh.generate_private_key('ssh-ed25519')
        encrypted_key.write_private_key(root / 'encrypted.key', 'openssh', passphrase=passphrase)
        public_keys = {'qa': key.convert_to_public(), 'qa-encrypted': encrypted_key.convert_to_public()}
        connections = root / 'credential-connections.log'
        connections.touch()
        extension_requests = root / 'extension-requests.log'
        extension_requests.touch()
        server_hash = os.environ.get('FS_QA_SFTP_SERVER_HASH') == '1'
        ledger_path = root / 'hash-events.log'
        wire_counts = {'large': 0, 'stage': 0}
        active_hash_tasks = set()
        servers = []
        try:
            for name in ('source', 'target'):
                data = root / name
                work = data / 'projects' / 'results' / '2026'
                work.mkdir(parents=True)
                (work / 'train.py').write_bytes(name.encode())
                (work / '보고서 #1%.txt').write_bytes(b'notes')
                (data / 'outside.txt').write_bytes(b'not in search root')
                if name == 'source':
                    many = data / 'many'
                    many.mkdir()
                    for number in range(1000):
                        (many / f'result-{number:04}.csv').touch()
                else:
                    # Advertise names via SFTP, without creating 50,000 files on the user's volume.
                    (data / 'projects' / 'catalog' / 'batch' / 'csv').mkdir(parents=True)
                counts = wire_counts if (name == 'source' and server_hash) else None
                connection_log = connections if name == 'source' else None
                request_log = extension_requests if name == 'source' else None
                listen_kwargs = {
                    'server_factory': lambda log=connection_log: Login(password, public_keys, log),
                    'server_host_keys': [asyncssh.generate_private_key('ssh-ed25519')],
                    'sftp_factory': lambda channel, base=data, c=counts, log=request_log: TestFiles(
                        channel, chroot=str(base), wire_counts=c, extension_requests=log
                    ),
                }
                if name == 'source' and server_hash:
                    listen_kwargs['process_factory'] = (
                        lambda process, base=data: _handle_hash_process(
                            process, base, ledger_path, active_hash_tasks
                        )
                    )
                    listen_kwargs['encoding'] = None
                server = await asyncssh.listen('127.0.0.1', 0, **listen_kwargs)
                servers.append(server)
            env = dict(os.environ, FS_QA_SFTP_PASSWORD=password, FS_QA_SFTP_PASSPHRASE=passphrase,
                       FS_QA_SFTP_ROOT=str(root))
            command = [*sys.argv[1:], '--sftp', *(str(s.get_port()) for s in servers)]
            child = await asyncio.create_subprocess_exec(*command, env=env)
            status = await child.wait()
            if not status and server_hash and env.get('FS_QA_SFTP_2GIB') == '1':
                if wire_counts != {'large': TWO_GIB + 1, 'stage': 0}:
                    raise AssertionError('Expected just one initial download and no verification downloads')
            return status
        finally:
            if server_hash:
                print(
                    f"SFTP_WIRE large_read_bytes={wire_counts['large']} stage_read_bytes={wire_counts['stage']}",
                    flush=True,
                )
            pending = list(active_hash_tasks)
            for task in pending:
                task.cancel()
            if pending:
                await asyncio.gather(*pending, return_exceptions=True)
            for server in servers:
                server.close()
                await server.wait_closed()


if __name__ == '__main__':
    sys.exit(asyncio.run(main()))

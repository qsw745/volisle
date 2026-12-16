"""本机负责核验备份、增量上传和公网回读，源站仅在验收成功后回收旧版。"""
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
from urllib.parse import quote

import website_origin as origin


def backup(host, releases, name, checksum, stage):
    # 优先用已有的完整本地成品。换电脑发布时，补回尚未在本机留档的快照。
    dist = stage.parent.parent if stage.name == 'site-stage' and stage.parent.name.startswith('Volisle-') else stage.parent
    candidate = dist / ('Volisle-' + name.split('-', 1)[1]) / 'site-stage'
    archive = dist / 'website-backups' / f'{name}-{checksum[:12]}'
    for path in (candidate, archive):
        manifest = path / origin.MANIFEST
        if manifest.is_file() and origin.digest(manifest) == checksum:
            origin.verify(path)
            return
    archive.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=archive.parent) as tmp:
        path = Path(tmp)
        subprocess.run(['rsync', '-rc', '--link-dest=' + str(stage),
                        f'{host}:{releases}/{name}/', tmp + '/'], check=True)
        if origin.digest(path / origin.MANIFEST) != checksum:
            raise ValueError(f'备份清单已变化 {name}')
        origin.verify(path)
        path.rename(archive)


def verify_public(files):
    for name, checksum in files.items():
        if not (name.startswith(('updates/', 'downloads/', 'b97/'))
                or name in ('index.html', 'download/index.html')):
            continue
        relative = name[:-10] if Path(name).name == 'index.html' else name
        url = 'https://qisw.top/volisle/' + quote(relative)
        h = hashlib.sha256()
        with subprocess.Popen(['curl', '-fsS', '--retry', '2', '--max-time', '300', url],
                              stdout=subprocess.PIPE) as curl:
            for block in iter(lambda: curl.stdout.read(1024 * 1024), b''):
                h.update(block)
        if curl.returncode or h.hexdigest() != checksum:
            raise ValueError(f'公网校验失败 {url}')
    print('公网下载、更新目录和页面均已核验')


def receive(ssh):
    line = ssh.stdout.readline()
    if not line:
        raise RuntimeError('源站连接结束，请核对上面的错误和实际站点指向')
    return json.loads(line)


def deploy(host, site, releases, action, name, stage=None):
    files = origin.verify(stage) if stage else None
    program = Path(origin.__file__).read_text()
    remote = shlex.join(['sudo', '-n', 'python3', '-c', program, site, releases, action, name])
    command = ['ssh', '-T', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15',
               '-o', 'ServerAliveInterval=20', host, remote]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as ssh:
        try:
            if stage:
                plan = receive(ssh)
                expected = origin.include_history(files, plan['current'])
                for old, checksum in plan['backups'].items():
                    backup(host, releases, old, checksum, stage)
                changed = [key for key in files if files[key] != plan['current'].get(key)]
                changed.append(origin.MANIFEST)
                subprocess.run(['rsync', '-r', '--files-from=-', str(stage) + '/',
                                host + ':' + plan['upload'] + '/'],
                               input='\n'.join(changed) + '\n', text=True, check=True)
                Path(str(stage) + '.previous-release').write_text(plan['previous'] + '\n')
                print(f"已上传 {len(changed)} 个文件，复用 {len(expected) + 1 - len(changed)} 个文件")
                print('ok', file=ssh.stdin, flush=True)
            live = receive(ssh)
            if stage and live['files'] != expected:
                raise ValueError('源站清单与本机不一致')
            verify_public(live['files'])
            print('ok', file=ssh.stdin, flush=True)
            result = receive(ssh)
        finally:
            # 中途退出时，源站收到 EOF 会撤销尚未确认的切换。
            ssh.stdin.close()
    if ssh.returncode:
        raise RuntimeError('源站操作未完成，请核对当前指向')
    current, previous = result['retained']
    print(f"当前 {current}，已清理 {result['removed']} 份旧发布目录")
    print(f'回滚命令：scripts/deploy-website.sh rollback {previous}')


if __name__ == '__main__':
    try:
        deploy(*sys.argv[1:6], stage=Path(sys.argv[6]) if len(sys.argv) == 7 else None)
    except (OSError, RuntimeError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f'发布未完成，{error}')

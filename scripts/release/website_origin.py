"""由 deploy-website.sh 通过 SSH 运行。发布锁覆盖切换、公网验收和旧目录回收。"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

NAME = re.compile(r'[0-9]{8}-[A-Za-z0-9.-]+')
MANIFEST = 'MANIFEST.sha256'


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def manifest(directory):
    if (directory / MANIFEST).is_symlink():
        raise ValueError(f'清单不能是符号链接 {directory}')
    files = {}
    for line in (directory / MANIFEST).read_text().splitlines():
        checksum, name = line.split('  ./', 1)
        if (not re.fullmatch('[0-9a-f]{64}', checksum) or name in files
                or name == MANIFEST or name.startswith('/') or '..' in name.split('/')
                or str(Path(name)) != name or name == '.'):
            raise ValueError(f'无效清单条目 {line}')
        files[name] = checksum
    if not {'index.html', 'download/index.html', 'updates/appcast.xml'} <= files.keys():
        raise ValueError(f'站点清单不完整 {directory}')
    return files


def verify(directory):
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(f'无效的发布目录 {directory}')
    actual = set()
    for path in directory.rglob('*'):
        if path.is_symlink() or not (path.is_file() or path.is_dir()):
            raise ValueError(f'发布目录含链接或特殊文件 {path}')
        if path.is_file():
            actual.add(str(path.relative_to(directory)))
    files = manifest(directory)
    if actual != set(files) | {MANIFEST}:
        raise ValueError(f'目录内容与清单不符 {directory}')
    for name, expected in files.items():
        if digest(directory / name) != expected:
            raise ValueError(f'文件校验失败 {directory / name}')
    return files


def exchange(**message):
    print(json.dumps(message), flush=True)
    if sys.stdin.readline().strip() != 'ok':
        raise RuntimeError('未收到本机确认，停止发布')


def switch(site, target):
    # 在同一文件系统上原子替换链接，临时名只属于本次发布。
    with tempfile.TemporaryDirectory(dir=site.parent, prefix='.volisle-') as tmp:
        link = Path(tmp) / 'next'
        link.symlink_to(target)
        os.replace(link, site)


def include_history(files, current):
    # b97 是独立的历史测试版下载页，不在 history.ts 内。
    result = files.copy()
    for name, checksum in current.items():
        if name.startswith(('downloads/', 'b97/')):
            if result.setdefault(name, checksum) != checksum:
                raise ValueError(f'历史下载同名文件内容已变更 {name}')
    return result


def write_manifest(directory, files):
    # 不原地改写已有清单。发布中断时，原清单仍可用于恢复。
    with tempfile.NamedTemporaryFile(mode='w', dir=directory, delete=False) as output:
        # 保留本地清单的条目顺序，避免仅因重排导致备份摘要失配。
        for name, checksum in files.items():
            output.write(f'{checksum}  ./{name}\n')
    path = Path(output.name)
    path.chmod(0o644)
    path.replace(directory / MANIFEST)


def prepare_rollback(target, previous, current):
    # 回滚页面和更新频道时，仍可通过已发出的下载直链取得较新的安装包。
    original = verify(target)
    files = include_history(original, current)
    added = []
    try:
        for name in files.keys() - original.keys():
            dest = target / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            os.link(previous / name, dest)
            added.append(dest)
        if added:
            write_manifest(target, files)
    except BaseException:
        for path in added:
            path.unlink()
        raise
    return files


def install(target, previous, current, upload):
    uploaded = manifest(upload)
    files = include_history(uploaded, current)
    # 只在新目录写文件。对硬链接执行 chmod/chown 或原地覆盖会修改回滚版。
    with tempfile.TemporaryDirectory(dir=target.parent, prefix='.stage-') as tmp:
        stage = Path(tmp)
        for name, checksum in files.items():
            dest = stage / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            if current.get(name) == checksum:
                os.link(previous / name, dest)
            else:
                source = upload / name
                if source.resolve() != source or not source.is_file():
                    raise ValueError(f'上传文件无效 {source}')
                shutil.copyfile(source, dest)
                dest.chmod(0o644)
        write_manifest(stage, files)
        if verify(stage) != files:
            raise ValueError('暂存清单在发布中发生变化')
        stage.chmod(0o755)
        stage.rename(target)
    return files


def publish(site, releases, action, name):
    if (action not in ('deploy', 'rollback') or not NAME.fullmatch(name)
            or not site.is_symlink() or releases.resolve() != releases):
        raise ValueError('站点路径或版本名无效')
    previous = site.resolve(strict=True)
    if previous.parent != releases or not NAME.fullmatch(previous.name):
        raise ValueError(f'当前版本不在发布目录内 {previous}')
    target = releases / name
    current = verify(previous)
    obsolete = {}
    if action == 'deploy':
        if target.exists() or target.is_symlink():
            raise FileExistsError(target)
        for path in releases.iterdir():
            if (path != previous and NAME.fullmatch(path.name) and not path.is_symlink()
                    and path.is_dir() and (path / MANIFEST).is_file()):
                obsolete[path] = digest(path / MANIFEST)
        with tempfile.TemporaryDirectory(prefix='volisle-upload-') as tmp:
            upload = Path(tmp).resolve()
            if os.geteuid() == 0:
                os.chown(upload, int(os.environ['SUDO_UID']), -1)
            exchange(previous=str(previous), upload=str(upload), current=current,
                     backups={p.name: sha for p, sha in obsolete.items()})
            files = install(target, previous, current, upload)
    else:
        files = prepare_rollback(target, previous, current)

    try:
        if site.resolve() != previous:
            raise RuntimeError('发布期间站点指向发生变化')
        switch(site, target)
        exchange(live=str(target), files=files)
    except BaseException:
        if site.resolve() == target:
            switch(site, previous)
        if action == 'deploy' and site.resolve() == previous:
            shutil.rmtree(target)
        raise

    for path, checksum in obsolete.items():
        if (site.resolve() != target or path.is_symlink() or path in (previous, target)
                or digest(path / MANIFEST) != checksum):
            raise RuntimeError(f'站点或历史目录已变更，保留 {path}')
        verify(path)
        shutil.rmtree(path)
    print(json.dumps(dict(retained=[target.name, previous.name], removed=len(obsolete))), flush=True)


def run(site, releases, action, name):
    os.umask(0o022)
    lock = os.open(releases, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        publish(site, releases, action, name)
    finally:
        os.close(lock)


if __name__ == '__main__':
    run(Path(sys.argv[1]), Path(sys.argv[2]), *sys.argv[3:])

"""The vps-service bundle's deploy kit and settings as Git holds them at a revision.

bin/install-deploy-kit installs the kit on the host from a revision, and bin/deploy-ci computes the same digest from
the revision it deploys; the receiver refuses to deploy when the installed kit differs. The kit is every file in
ops/vps-service/, the app's Caddy sites in ops/Caddyfile, and the bundle's settings from .project-starter.json, so
a change to any of them needs a kit installation. See docs/vps-service/README.md.
"""
import io
import json
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.append(str(ROOT / 'ops/vps-service'))
from _vps_kit import BUNDLE, CADDY_SITES, SETTINGS, check_settings, kit_digest  # noqa: E402,F401

KIT = 'ops/vps-service'
RECEIVER = 'receive-release'
# The kit's scripts; the receiver goes to /usr/local/sbin, the rest to /usr/local/lib/SERVICE-deploy.
SCRIPTS = (RECEIVER, 'deploy-release', 'run-release-script', 'prune-releases', 'isolation-generator', 'host-job',
           '_vps_kit.py')


def git(*args, text=True):
    return subprocess.run(('git', *args), check=True, cwd=ROOT, text=text, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE).stdout


def settings_text(manifest):
    """Return the bundle's checked settings from .project-starter.json's text, as the kit's settings.json holds them."""
    try:
        settings = json.loads(manifest)['bundles'][BUNDLE]
    except (ValueError, KeyError, TypeError):
        raise ValueError(f'.project-starter.json does not enable the {BUNDLE} bundle.') from None
    return json.dumps(check_settings(settings), indent=2, sort_keys=True) + '\n'


def checked_kit(revision):
    """Return the kit's {name: bytes} from Git at a revision, never from the working tree."""
    # git archive refuses a path the revision lacks, so ask only for those it has, and name the rest below.
    present = git('ls-tree', '--name-only', revision, '--', KIT, 'ops/' + CADDY_SITES, '.project-starter.json').split()
    if '.project-starter.json' not in present:
        raise ValueError(f'The revision has no .project-starter.json, so it does not enable the {BUNDLE} bundle.')
    files = {}
    with tarfile.open(fileobj=io.BytesIO(git('archive', '--format=tar', revision, *present, text=False))) as tree:
        for member in tree.getmembers():
            path = PurePosixPath(member.name)
            if not member.isfile():
                continue
            if str(path.parent) == KIT and path.name in SCRIPTS:
                files[path.name] = tree.extractfile(member).read()
            elif str(path) == 'ops/' + CADDY_SITES:
                files[CADDY_SITES] = tree.extractfile(member).read()
            elif str(path) == '.project-starter.json':
                files[SETTINGS] = settings_text(tree.extractfile(member).read().decode()).encode()
    missing = [f'{KIT}/{name}' for name in SCRIPTS if name not in files]
    missing += [f'ops/{CADDY_SITES}'] if CADDY_SITES not in files else []
    if missing:
        raise ValueError(f"The revision lacks deploy kit files: {', '.join(missing)}.")
    return files


def settings_at(files):
    return json.loads(files[SETTINGS])


def kit_archive(files):
    """Return the kit as an uncompressed tar stream of flat file names, with scripts executable."""
    stream = io.BytesIO()
    with tarfile.open(fileobj=stream, mode='w') as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name)
            member.size = len(data)
            member.mode = 0o755 if name in SCRIPTS and not name.endswith('.py') else 0o644
            archive.addfile(member, io.BytesIO(data))
    return stream.getvalue()


def trailer_prefix(service):
    """Return the deploy-skip trailers' prefix, such as Groceries-Deploy for groceries."""
    return '-'.join(part.capitalize() for part in service.split('-')) + '-Deploy'

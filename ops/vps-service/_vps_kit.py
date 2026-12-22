"""Shared by the vps-service deploy kit's host scripts, and by bin/_vps_service.py to check settings and digest the kit.

The kit's scripts run as root on the host from /usr/local/lib/SERVICE-deploy, where bin/install-deploy-kit installs
them from Git; the receiver runs from /usr/local/sbin/SERVICE-receive-release. Each finds the host's root and its
service from its own installed path, so the same scripts run against a fixture directory in tests. Paths that systemd
reads, such as those in units, are always the host's real paths. The host runs Python 3.12, Ubuntu 24.04's, so this
module and the scripts use nothing newer. See docs/vps-service/README.md.
"""
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shlex

BUNDLE = 'vps-service'
SERVICE = re.compile(r'[a-z][a-z0-9]*(?:-[a-z0-9]+)*')
# The bundle's service and unit names are single words, so SERVICE-UNIT.service and /var/lib/SERVICE-deploy never
# collide with another app's.
WORD_NAME = re.compile(r'[a-z][a-z0-9]*')
USER = re.compile(r'[a-z_][a-z0-9_-]{0,31}')
REVISION = re.compile(r'[0-9a-f]{40}')
DIGEST = re.compile(r'[0-9a-f]{64}')
# Words that go unquoted into ExecStart= and systemd-run: no whitespace, quotes, '$', '%', or '\'.
WORD = re.compile(r'[A-Za-z0-9._/=:,+@-]+')
# The words an operator gives run-release-script may also hold a URL's query string. They reach only systemd-run, as
# arguments, and it runs them without a shell, though it expands '$'.
OPERATOR_WORD = re.compile(r'[A-Za-z0-9._/=:,+@?&-]+')
ENVIRONMENT_NAME = re.compile(r'[A-Z_][A-Z0-9_]*')
SIZE = re.compile(r'[1-9][0-9]*[KMG]')
QUOTA = re.compile(r'[1-9][0-9]*%')
RETENTION = re.compile(r'[1-9][0-9]*(?:h|day|week|month)')
# A host list path: absolute, with no '..', whitespace, quotes, or systemd specifiers.
HOST_PATH = re.compile(r'/[A-Za-z0-9._/-]*')
UNIT = re.compile(r'[A-Za-z0-9@_.-]+')
URL = re.compile(r'https://[a-z0-9]+(?:[.-][a-z0-9]+)*\.[a-z]{2,}')
HEALTH_PATH = re.compile(r'/[A-Za-z0-9/._~-]*')
REPOSITORY = re.compile(r'[A-Za-z0-9-]+/[A-Za-z0-9._-]+')
# A PostgreSQL database name the restore check can extend into a scratch database's name.
DATABASE = re.compile(r'[a-z_][a-z0-9_]{0,40}')
DURATION = re.compile(r'[1-9][0-9]*(?:s|min|h)')
# A directory in the release that a unit writes; ':' would split a BindPaths= entry.
RELEASE_PATH = re.compile(r'[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*')
HOST_FILE = re.compile(r'[A-Za-z0-9_][A-Za-z0-9@_.-]*')
# A PostgreSQL setting line: name, optional '=', and a quoted or bare value.
POSTGRESQL_SETTING = re.compile(r"\s*([A-Za-z_][A-Za-z0-9_.]*)\s*=?\s*('(?:[^']|'')*'|[^\s#']+)\s*(#.*)?")

# The host's real paths. Host.path() puts one under the host's root.
NODE = '/opt/node/current/bin/node'
PYTHON = '/usr/bin/python3'
SYSTEMCTL = '/usr/bin/systemctl'
SYSTEMD_RUN = '/usr/bin/systemd-run'
JOURNALCTL = '/usr/bin/journalctl'
INSTALL_PROGRAM = '/usr/bin/install'
UNIT_DIRECTORY = '/etc/systemd/system'
JOURNALD_DIRECTORY = '/etc/systemd'
GENERATORS = '/etc/systemd/system-generators'
# systemd passes generators this directory first, and clears it before each run.
GENERATED = '/run/systemd/generator'
ISOLATION = '50-isolation.conf'
CADDYFILE = '/etc/caddy/Caddyfile'
# jubishop/vps-infra installs this from its hosted-apps inventory; see docs/vps-service/README.md#isolation.
HOSTED_APPS = '/etc/vps-infra/hosted-apps.json'
# The kit's own scripts; the receiver goes to /usr/local/sbin, the rest to /usr/local/lib/SERVICE-deploy.
RECEIVER = 'receive-release'
SCRIPTS = (RECEIVER, 'deploy-release', 'run-release-script', 'prune-releases', 'isolation-generator', 'host-job',
           '_vps_kit.py')
# Kit files that are not scripts, beside the scripts in the kit directory.
SETTINGS = 'settings.json'
CADDY_SITES = 'Caddyfile'
# The app's own kit files, which the kit directory holds beside the kit's: scripts its units run, those units, and
# POSTGRESQL_CONF. See docs/vps-service/README.md#host-files.
HOST_FILES = 'ops/host'
POSTGRESQL_CONF = 'postgresql.conf'
# The receiver's own commands, which a statusFiles command can't replace.
COMMANDS = ('status', 'upload', 'deploy', 'discard', 'finalize')
# The kit's scripts get this environment, never the caller's.
ENVIRONMENT = {'PATH': '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin', 'LANG': 'C.UTF-8'}
# Remote steps exit with this status when activation failed and no healthy release is running.
PRODUCTION_DOWN = 69
# bin/deploy-ci deletes the release artifact before uploading it, so a retry must rebuild it.
RETRY = 'use Re-run all jobs in GitHub Actions'
INSTALL = 'From a trusted checkout, run bin/install-deploy-kit root@HOST REVISION'

# Every unit of the app, and each release command run through run-release-script, gets this sandbox. Hidden paths
# come from the host's hosted-apps list: the isolation generator adds them to the units, and run-release-script to
# its transient units.
SANDBOX = (
    'NoNewPrivileges=true', 'PrivateTmp=true', 'PrivateDevices=true', 'ProtectSystem=strict', 'ProtectHome=true',
    'ProtectKernelTunables=true', 'ProtectKernelModules=true', 'ProtectKernelLogs=true', 'ProtectControlGroups=true',
    'ProtectClock=true', 'ProtectHostname=true', 'ProtectProc=invisible', 'ProcSubset=pid',
    'RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6', 'RestrictNamespaces=true', 'RestrictRealtime=true',
    'RestrictSUIDSGID=true', 'LockPersonality=true', 'SystemCallFilter=@system-service',
    'SystemCallArchitectures=native', 'SystemCallErrorNumber=EPERM', 'CapabilityBoundingSet=', 'UMask=0077')
# A static binary writes no executable memory; V8's JIT does, so Node runs without this.
STATIC_SANDBOX = ('MemoryDenyWriteExecute=true',)
# The first line of every unit the kit writes, which marks the units a later deployment may replace or remove. One from
# the app's own HOST_FILES goes on to say so.
GENERATED_UNIT = f'# Generated by the {BUNDLE} deploy kit'
OWN_UNIT = f'{GENERATED_UNIT} from {HOST_FILES}/'
# The line in an app's own unit that the kit replaces with its jobs' sandbox, isolation included.
SANDBOX_LINE = '# vps-service: sandbox'
# The section of an app's own unit that holds its failure alert's words. systemd ignores a section named X-.
ALERT_SECTION = '[X-Alert]'
# Unit names the kit gives its own units, which the app's units can't take: SERVICE-deploy-REVISION.service and
# SERVICE-backup.service.
RESERVED_UNITS = ('deploy', 'backup')

# Backups: see docs/vps-service/README.md#backups. jubishop/vps-infra keeps the latest restic here.
RESTIC = '/usr/local/bin/restic'
# What the backup jobs and failure alerts read from /etc/SERVICE/backup.env, which deployments require.
BACKUP_ENVIRONMENT = ('RESTIC_REPOSITORY', 'RESTIC_PASSWORD', 'AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY',
                      'EMAIL_FROM', 'RESEND_API_KEY', 'BACKUP_ALERT_TO')
# Each job that host-job runs as SERVICE-JOB.service, started by SERVICE-JOB.timer: its description, its schedule,
# and how long systemd lets it run. Deployments run the backup under the deploy lock, so it stops well inside the
# 20-minute deploy job. The backup-age check runs seven hours after backups, so one missed backup is over 30 hours
# old, and the size check retries a failed warning well within Resend's 24-hour idempotency window.
JOBS = {
    'backup': ('daily backup', '*-*-* 12:00:00 UTC', '15min'),
    'restore-check': ('weekly restore check', 'Sat *-*-* 14:00:00 UTC', '1h'),
    'backup-age': ('daily stale-backup check', '*-*-* 19:00:00 UTC', '15min'),
    'backup-size': ('backup storage check every six hours', '*-*-* 00,06,12,18:30:00 UTC', '15min'),
}
# systemd stops a release command that a deployment runs after this long, so a hung migration can't hold the deploy
# lock forever.
DEPLOYMENT_COMMAND_LIMIT = '15min'


class Host:
    """A host's real paths for one service, under ROOT: / on the server, a fixture directory in tests."""

    def __init__(self, root, service):
        self.root, self.service = Path(root), service
        self.app = '/opt/' + service
        self.releases = self.app + '/releases'
        self.current = self.app + '/current'
        self.kit = '/usr/local/lib/' + service + '-deploy'
        self.receiver = '/usr/local/sbin/' + service + '-receive-release'
        self.upload = '/var/lib/' + service + '-deploy/release.tar.gz'
        self.secrets = '/etc/' + service + '/app.env'

    def path(self, real):
        return self.root / real.lstrip('/')

    @classmethod
    def from_kit(cls, script):
        """Return the host of a script installed in /usr/local/lib/SERVICE-deploy."""
        kit = Path(script).resolve().parent
        service = kit.name[:-len('-deploy')]
        if not kit.name.endswith('-deploy') or not SERVICE.fullmatch(service) or kit.parent.parts[-3:] != (
                'usr', 'local', 'lib'):
            raise ValueError(f'{script} is not in a deploy kit at /usr/local/lib/SERVICE-deploy.')
        return cls(kit.parents[3], service)

    @classmethod
    def from_receiver(cls, script):
        """Return the host of the receiver installed as /usr/local/sbin/SERVICE-receive-release."""
        path = Path(script).resolve()
        service = path.name[:-len('-receive-release')]
        if not path.name.endswith('-receive-release') or not SERVICE.fullmatch(service) or path.parent.parts[-3:] != (
                'usr', 'local', 'sbin'):
            raise ValueError(f'{script} is not installed as /usr/local/sbin/SERVICE-receive-release.')
        return cls(path.parents[3], service)

    def settings(self):
        """Return the installed kit's checked settings."""
        try:
            raw = json.loads(self.path(self.kit + '/' + SETTINGS).read_text())
        except (OSError, ValueError) as error:
            raise ValueError(f'Could not read the deploy kit\'s settings: {error}. '
                             f'{INSTALL} to reinstall it.') from None
        settings = check_settings(raw)
        if settings['service'] != self.service:
            raise ValueError(f'The deploy kit at {self.kit} holds settings for {settings["service"]}.')
        return settings

    def kit_files(self):
        """Return the installed kit's files by name, the receiver as receive-release, as bin/_vps_service.py does."""
        files = {'receive-release': self.path(self.receiver).read_bytes()}
        kit = self.path(self.kit)
        if kit.exists():
            for path in kit.iterdir():
                if path.is_symlink() or not path.is_file():
                    raise ValueError(f'Unexpected entry {path.name} in the deploy kit. {INSTALL} to reinstall it.')
                files[path.name] = path.read_bytes()
        return files

    def own_file(self, name):
        """Return the text of one of the app's own files in the installed kit, or None."""
        path = self.path(self.kit + '/' + name)
        return path.read_text() if name in own_files([name]) and path.is_file() else None

    def units(self, settings):
        """Return {unit name: text} for every unit deployment installs: the settings' and the app's own."""
        kit = self.path(self.kit)
        own = {path.name: path.read_text() for path in kit.iterdir()
               if unit_file(path.name) and own_files([path.name])}
        return {**render_units(settings), **{name: render_own_unit(name, text) for name, text in own.items()}}


def kit_digest(files):
    """Digest the kit's {name: bytes}, the same from Git and as installed."""
    listing = ''.join(f'{hashlib.sha256(data).hexdigest()}  {name}\n' for name, data in sorted(files.items()))
    return hashlib.sha256(listing.encode()).hexdigest()


REQUIRED_SETTINGS = ('service', 'user', 'repository', 'publicUrl', 'port', 'healthPath', 'runtime', 'units',
                     'activation', 'journal', 'backup')
# bundle.json lists only the settings every app needs, so bin/sync asks for no other; see
# docs/vps-service/README.md#optional-settings.
OPTIONAL_SETTINGS = ('requires', 'stateDirectory', 'healthChecks', 'postgresqlConf', 'statusFiles')
OPTIONAL_UNIT_SETTINGS = ('memoryHigh', 'successExitStatus', 'restartBackoff', 'logMemoryPeak', 'writable', 'cache')


def check_settings(raw):
    """Return the bundle's settings, or raise ValueError naming every problem."""
    problems = []

    def require(ok, text):
        if not ok:
            problems.append(text)
        return ok

    if not isinstance(raw, dict):
        raise ValueError(f'The {BUNDLE} settings must be a JSON object.')
    # A misspelled optional setting would otherwise change nothing without a word.
    unknown = sorted(set(raw) - set(REQUIRED_SETTINGS) - set(OPTIONAL_SETTINGS))
    require(not unknown, f'the bundle has no setting named {", ".join(unknown)}')
    service, runtime = raw.get('service'), raw.get('runtime')
    require(isinstance(service, str) and WORD_NAME.fullmatch(service) and len(service) <= 32,
            'service must be one lowercase word, such as groceries, of at most 32 characters')
    require(isinstance(raw.get('user'), str) and USER.fullmatch(raw['user']) and raw['user'] != 'root',
            'user must name an unprivileged system user, never root')
    require(isinstance(raw.get('repository'), str) and REPOSITORY.fullmatch(raw['repository']),
            'repository must be the GitHub OWNER/NAME that deploys')
    require(isinstance(raw.get('publicUrl'), str) and URL.fullmatch(raw['publicUrl']),
            'publicUrl must be an https:// origin with no path, such as https://app.example.com')
    port = raw.get('port')
    require(isinstance(port, int) and not isinstance(port, bool) and 1024 <= port <= 65535,
            'port must be the loopback port number the web unit listens on, from 1024 to 65535')
    require(isinstance(raw.get('healthPath'), str) and HEALTH_PATH.fullmatch(raw['healthPath']),
            'healthPath must be a path, such as /health')
    require(runtime in ('static', 'node'), 'runtime must be static or node')
    units = raw.get('units')
    if require(isinstance(units, dict) and 'web' in units, 'units must map unit names to units, including web'):
        for name, unit in sorted(units.items()):
            where = f'units.{name}'
            require(WORD_NAME.fullmatch(name) is not None and name not in RESERVED_UNITS,
                    f'{where}: a unit name is one lowercase word, other than deploy and backup')
            if not require(isinstance(unit, dict), f'{where} must be an object'):
                continue
            require(set(unit) <= {'command', 'memoryMax', 'cpuQuota', 'environment', *OPTIONAL_UNIT_SETTINGS},
                    f'{where} holds only command, memoryMax, cpuQuota, environment, '
                    f'{", ".join(OPTIONAL_UNIT_SETTINGS[:-1])}, and {OPTIONAL_UNIT_SETTINGS[-1]}')
            check_command(unit.get('command'), runtime, where + '.command', require)
            require(isinstance(unit.get('memoryMax'), str) and SIZE.fullmatch(unit['memoryMax']),
                    f'{where}.memoryMax must be a size, such as 128M')
            require(isinstance(unit.get('cpuQuota'), str) and QUOTA.fullmatch(unit['cpuQuota']),
                    f'{where}.cpuQuota must be a percentage, such as 50%')
            environment = unit.get('environment', {})
            require(isinstance(environment, dict) and all(
                ENVIRONMENT_NAME.fullmatch(key) and isinstance(value, str) and WORD.fullmatch(value)
                and key not in ('PORT', 'HOST') for key, value in environment.items()),
                f'{where}.environment must map variable names to plain values, without PORT or HOST')
            check_unit_options(unit, where, require)
    activation = raw.get('activation')
    if require(isinstance(activation, list), 'activation must list the release commands to run before switching'):
        for index, command in enumerate(activation):
            check_command(command, runtime, f'activation[{index}]', require)
    journal = raw.get('journal')
    if require(isinstance(journal, dict) and set(journal) == {'namespace', 'retention', 'maxUse'},
               'journal must hold namespace, retention, and maxUse'):
        require(isinstance(journal['namespace'], str) and SERVICE.fullmatch(journal['namespace']),
                'journal.namespace must be a lowercase name, such as the service')
        require(isinstance(journal['retention'], str) and RETENTION.fullmatch(journal['retention']),
                'journal.retention must be a duration, such as 30day')
        require(isinstance(journal['maxUse'], str) and SIZE.fullmatch(journal['maxUse']),
                'journal.maxUse must be a size, such as 64M')
    if require('backup' in raw and (raw['backup'] is False or isinstance(raw['backup'], dict)),
               'backup must be false, or an object naming the database to back up'):
        check_backup(raw['backup'], service if isinstance(service, str) else 'SERVICE', require)
    check_options(raw, require)
    if problems:
        raise ValueError(f'Invalid {BUNDLE} settings: ' + '; '.join(problems) + '.')
    return raw


def check_unit_options(unit, where, require):
    """Check the settings only some units need, each of which leaves the unit unchanged when absent."""
    require('memoryHigh' not in unit or isinstance(unit['memoryHigh'], str) and SIZE.fullmatch(unit['memoryHigh']),
            f'{where}.memoryHigh must be a size below memoryMax, such as 96M')
    statuses = unit.get('successExitStatus', [])
    require(isinstance(statuses, list) and all(isinstance(status, int) and not isinstance(status, bool)
                                               and 1 <= status <= 255 for status in statuses),
            f'{where}.successExitStatus must list exit statuses from 1 to 255, such as [143]')
    backoff = unit.get('restartBackoff')
    require('restartBackoff' not in unit or isinstance(backoff, dict) and set(backoff) == {'steps', 'maxDelay'}
            and isinstance(backoff['steps'], int) and not isinstance(backoff['steps'], bool)
            and 1 <= backoff['steps'] <= 100 and isinstance(backoff['maxDelay'], str)
            and DURATION.fullmatch(backoff['maxDelay']),
            f'{where}.restartBackoff must hold steps, a count, and maxDelay, such as {{"steps": 6, "maxDelay": '
            '"5min"}')
    require(isinstance(unit.get('logMemoryPeak', False), bool), f'{where}.logMemoryPeak must be true or false')
    writable, cache = unit.get('writable', []), unit.get('cache', {})
    require(isinstance(writable, list) and all(release_path(path) for path in writable),
            f'{where}.writable must list directories in the release, such as [".next/cache"]')
    require(isinstance(cache, dict) and all(WORD_NAME.fullmatch(name) and release_path(path)
                                            for name, path in cache.items()),
            f'{where}.cache must map one-word names to directories in the release, such as '
            '{"images": ".next/cache/images"}')


def check_options(raw, require):
    """Check the settings that only some apps need, each of which changes nothing when absent."""
    service = raw['service'] if isinstance(raw.get('service'), str) else 'SERVICE'
    generated = {f'{service}-{name}.service' for name in raw['units']} if isinstance(raw.get('units'), dict) else set()
    requires = raw.get('requires', [])
    require(isinstance(requires, list) and all(isinstance(unit, str) and UNIT.fullmatch(unit) and unit.endswith(
        '.service') and unit not in generated for unit in requires),
        f'requires must list services other than the app\'s units, such as ["{service}-db.service"]')
    state = raw.get('stateDirectory', True)
    if require(isinstance(state, bool), 'stateDirectory must be true or false') and not state:
        require(not isinstance(raw.get('backup'), dict) or 'sqlite' not in raw['backup'],
                f'stateDirectory can\'t be false with a SQLite backup, whose database is in /var/lib/{service}')
    checks = raw.get('healthChecks', [])
    if require(isinstance(checks, list), 'healthChecks must list pages to check beside healthPath'):
        for index, check in enumerate(checks):
            bodies = {'equals', 'contains', 'excludes'}
            require(isinstance(check, dict) and isinstance(check.get('path'), str) and HEALTH_PATH.fullmatch(
                check['path']) and set(check) - {'path'} and set(check) <= {'path', *bodies} and all(
                isinstance(check[name], str) and check[name].strip() and '\n' not in check[name]
                for name in bodies & set(check)),
                f'healthChecks[{index}] must hold a path and equals, contains, or excludes, each a line of text, such '
                'as {"path": "/login", "contains": "Sign in"}')
    conf = raw.get('postgresqlConf')
    require('postgresqlConf' not in raw or isinstance(conf, str) and normalized(conf)
            and conf.endswith('/' + POSTGRESQL_CONF),
            f'postgresqlConf must be the path of the server\'s {POSTGRESQL_CONF} on the host')
    files = raw.get('statusFiles', {})
    require(isinstance(files, dict) and all(
        SERVICE.fullmatch(command) and command not in COMMANDS and isinstance(path, str) and normalized(path)
        and re.fullmatch(rf'/var/lib/{re.escape(service)}(?:-[a-z0-9]+)*/[^/]+', path)
        for command, path in files.items()),
        f'statusFiles must map commands other than the receiver\'s own to files in one of the app\'s state '
        f'directories, such as {{"update-status": "/var/lib/{service}-updates/status.json"}}')


def check_backup(backup, service, require):
    if backup is False:
        return
    require(set(backup) <= {'sqlite', 'postgresql', 'files', 'verifyQuery', 'warnAbove'},
            'backup holds only sqlite or postgresql, files, verifyQuery, and warnAbove')
    require(('sqlite' in backup) != ('postgresql' in backup), 'backup names one database, sqlite or postgresql')
    state = f'/var/lib/{service}'
    sqlite = backup.get('sqlite')
    if 'sqlite' in backup:
        require(app_data_path(sqlite, state),
                f'backup.sqlite must be the database file\'s path in {state}, such as {state}/{service}.sqlite3')
    if 'postgresql' in backup:
        check_postgresql(backup['postgresql'], require)
    files = backup.get('files', [])
    if require(isinstance(files, list) and all(app_data_path(path, state) for path in files),
               f'backup.files must list paths in {state}, such as {state}/photos'):
        require(not files or 'sqlite' in backup, 'backup.files needs sqlite: PostgreSQL backups run as the '
                "database's user, which can't read the app's files")
        require(not any(isinstance(sqlite, str) and (sqlite == path or sqlite.startswith(path + '/'))
                        for path in files),
                'backup.files must not hold the live database, which the backup copies through SQLite')
    query = backup.get('verifyQuery')
    require(query is None or isinstance(query, str) and query.strip() and '\n' not in query and len(query) <= 1000,
            'backup.verifyQuery must be one line of SQL, such as SELECT count(*) FROM items')
    require(isinstance(backup.get('warnAbove'), str) and SIZE.fullmatch(backup['warnAbove']),
            'backup.warnAbove must be the backup bucket size to warn above, such as 1G')


def normalized(path):
    """Report whether path is a normalized absolute path."""
    return HOST_PATH.fullmatch(path) is not None and str(PurePosixPath(path)) == path and '..' not in path.split('/')


def app_data_path(path, state):
    """Report whether path is a normalized path inside the app's state directory."""
    return isinstance(path, str) and normalized(path) and path.startswith(state + '/')


def release_path(path):
    """Report whether path is a normalized path inside a release, other than the release itself."""
    return (isinstance(path, str) and RELEASE_PATH.fullmatch(path) is not None
            and not {'.', '..'} & set(path.split('/')))


def check_postgresql(database, require):
    fields = {'database', 'user', 'role', 'socket', 'port', 'version', 'unit'}
    if not require(isinstance(database, dict) and set(database) == fields,
                   'backup.postgresql must hold database, user, role, socket, port, version, and unit'):
        return
    require(isinstance(database['database'], str) and DATABASE.fullmatch(database['database']),
            'backup.postgresql.database must be the database\'s lowercase name')
    for name in ('user', 'role'):
        require(isinstance(database[name], str) and USER.fullmatch(database[name]) and database[name] != 'root',
                f'backup.postgresql.{name} must name an unprivileged user or role, never root')
    require(isinstance(database['socket'], str) and HOST_PATH.fullmatch(database['socket']),
            'backup.postgresql.socket must be the directory of the server\'s Unix socket, such as /run/app-db')
    port, version = database['port'], database['version']
    require(isinstance(port, int) and not isinstance(port, bool) and 1024 <= port <= 65535,
            'backup.postgresql.port must be the server\'s port number')
    require(isinstance(version, int) and not isinstance(version, bool) and 10 <= version <= 99,
            'backup.postgresql.version must be the server\'s major version, such as 18')
    require(isinstance(database['unit'], str) and UNIT.fullmatch(database['unit'])
            and database['unit'].endswith('.service'), 'backup.postgresql.unit must name the server\'s service')


def check_command(command, runtime, where, require, plain=WORD):
    if not require(isinstance(command, list) and command and all(
            isinstance(word, str) and plain.fullmatch(word) for word in command),
            f'{where} must list plain words, such as ["bin/server", "serve"]'):
        return
    if runtime == 'static':
        path = PurePosixPath(command[0])
        require(not path.is_absolute() and '..' not in path.parts,
                f'{where} must start with a program inside the release, such as bin/server')


def unit_names(settings):
    """Return the app's units, which deployments restart and check."""
    return [f'{settings["service"]}-{name}.service' for name in sorted(settings['units'])]


def app_unit(service, name):
    """Report whether a unit name is one of the app's units, from these settings or earlier ones."""
    word = name[len(service) + 1:-len('.service')] if name.startswith(service + '-') and name.endswith(
        '.service') else ''
    return WORD_NAME.fullmatch(word) is not None and word not in RESERVED_UNITS


def isolation_assertion(name):
    """Return the line that keeps a unit from starting without its isolation drop-in."""
    return f'AssertPathExists={GENERATED}/{name}.d/{ISOLATION}'


def isolated_units(units):
    """Return which of {unit name: text} the isolation generator hides the other apps from: each that asserts it."""
    return [name for name, text in sorted(units.items()) if isolation_assertion(name) in text.splitlines()]


# The app's own kit files.

def own_files(names):
    """Return which kit file names are the app's own, from HOST_FILES, rather than the kit's."""
    return sorted(set(names) - {*SCRIPTS, SETTINGS, CADDY_SITES})


def unit_file(name):
    return name.endswith(('.service', '.timer'))


def check_own_files(settings, files):
    """Stop when a kit's {name: bytes} holds files of the app's own that a deployment couldn't use as they are."""
    problems, service, generated = [], settings['service'], render_units(settings)
    unit = re.compile(re.escape(service) + r'-[a-z0-9]+(?:-[a-z0-9]+)*@?\.(?:service|timer)')
    own = own_files(files)
    for name in own:
        if not unit_file(name):
            continue
        if not unit.fullmatch(name) or name in generated or name.startswith(f'{service}-deploy'):
            problems.append(f'{name} must be a unit of the app\'s own, such as {service}-NAME.service, that the kit '
                            'doesn\'t generate')
            continue
        try:
            render_own_unit(name, files[name].decode())
            own_alert(files[name].decode())
        except ValueError as error:
            problems.append(f'{name}: {error}')
    if ('postgresqlConf' in settings) != (POSTGRESQL_CONF in own):
        problems.append(f'the postgresqlConf setting and {HOST_FILES}/{POSTGRESQL_CONF} need each other')
    elif POSTGRESQL_CONF in own:
        try:
            postgresql_settings(files[POSTGRESQL_CONF].decode(), strict=True)
        except ValueError as error:
            problems.append(str(error))
    if problems:
        raise ValueError(f'{HOST_FILES} can\'t be installed: ' + '; '.join(problems) + '.')


def unit_sections(text):
    """Yield each line of a unit file with the section header it is under."""
    section = None
    for line in text.splitlines():
        if line.startswith('['):
            section = line.strip()
        yield section, line


def render_own_unit(name, text):
    """Return one of the app's own units as deployment installs it: marked as the kit's, with its SANDBOX_LINE replaced
    by the sandbox of the kit's jobs and the assertion that hides every other app from it."""
    lines, sandboxed = [f'{OWN_UNIT}{name}; each deployment replaces it.'], False
    for section, line in unit_sections(text):
        if line.strip() == SANDBOX_LINE:
            if section != '[Service]':
                raise ValueError(f'"{SANDBOX_LINE}" goes in [Service]')
            sandboxed = True
            lines += [*SANDBOX, *STATIC_SANDBOX]
        else:
            lines.append(line)
    if sandboxed:
        if '[Unit]' not in lines:
            raise ValueError(f'"{SANDBOX_LINE}" needs a [Unit] section too')
        lines.insert(lines.index('[Unit]') + 1, isolation_assertion(name))
    return '\n'.join(lines) + '\n'


def own_alert(text):
    """Return an app's own unit's failure alert, (subject, summary), from its ALERT_SECTION, or None without one."""
    values = {'Subject': [], 'Summary': []}
    present = False
    for section, line in unit_sections(text):
        if section != ALERT_SECTION:
            continue
        present = True
        key, equals, value = line.partition('=')
        if equals and key in values:
            values[key].append(value.strip())
        elif line.strip() and not line.startswith(('[', '#', ';')):
            raise ValueError(f'{ALERT_SECTION} holds only Subject= and Summary= lines')
    if not present:
        return None
    if len(values['Subject']) != 1 or not values['Summary']:
        raise ValueError(f'{ALERT_SECTION} needs one Subject= line and at least one Summary= line')
    return values['Subject'][0], ' '.join(values['Summary'])


def postgresql_settings(text, strict):
    """Return the value PostgreSQL applies for each setting: the last one in the file."""
    settings = {}
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.strip().startswith('#'):
            continue
        match = POSTGRESQL_SETTING.fullmatch(line)
        if not match:
            if strict:
                raise ValueError(f'{HOST_FILES}/{POSTGRESQL_CONF} has an unreadable line {number}')
            continue
        value = match[2]
        if value.startswith("'"):
            value = value[1:-1].replace("''", "'")
        settings[match[1].lower()] = value
    return settings


def body_problem(check, body):
    """Return how a page's body fails one of the healthChecks, or None."""
    if 'equals' in check and body.strip() != check['equals'].strip():
        return f'{check["path"]} did not answer exactly {check["equals"]!r}'
    if 'contains' in check and check['contains'] not in body:
        return f'{check["path"]} does not contain {check["contains"]!r}'
    if 'excludes' in check and check['excludes'] in body:
        return f'{check["path"]} contains {check["excludes"]!r}'
    return None


def backup_user(settings):
    """Return the user the backup jobs and alerts run as: PostgreSQL's, or the app's, which owns its SQLite data."""
    backup = settings['backup']
    return backup['postgresql']['user'] if 'postgresql' in backup else settings['user']


def backup_directory(service):
    return f'/var/lib/{service}-backup'


def size_bytes(size):
    """Return a size such as 1G in bytes, counting as R2 bills: 1G is 1,000,000,000 bytes."""
    return int(size[:-1]) * 1000 ** ('KMG'.index(size[-1]) + 1)


def release_command(settings, release, words):
    """Return the argv that runs a release command, from a real release path, in the runtime."""
    if settings['runtime'] == 'static':
        return [release + '/' + words[0], *words[1:]]
    return [NODE, *words]


def sandbox(settings):
    return SANDBOX + (STATIC_SANDBOX if settings['runtime'] == 'static' else ())


def environment(settings, name):
    """Return a unit's environment: its port for the web, the runtime's, and its own settings."""
    values = {'PORT': str(settings['port']), 'HOST': '127.0.0.1'} if name == 'web' else {}
    if settings['runtime'] == 'node':
        values['NODE_ENV'] = 'production'
    values.update(settings['units'][name].get('environment', {}))
    return values


def render_units(settings):
    """Return {unit name: text} for the app's systemd units."""
    service, units = settings['service'], {}
    for name in sorted(settings['units']):
        unit = settings['units'][name]
        unit_name = f'{service}-{name}.service'
        current = f'/opt/{service}/current'
        requires = settings.get('requires', [])
        lines = [
            GENERATED_UNIT + ' from .project-starter.json; each deployment replaces it.',
            '[Unit]', f'Description={service} {name}', 'After=network-online.target', 'Wants=network-online.target',
            *(f'{directive}={required}' for required in requires for directive in ('After', 'Requires')),
            'StartLimitIntervalSec=60', 'StartLimitBurst=5',
            '# The kit\'s isolation generator writes this drop-in from the host\'s hosted-apps list, hiding every',
            '# other app. Without it, as when the list is unreadable, the unit refuses to start.',
            isolation_assertion(unit_name),
            '', '[Service]', f'User={settings["user"]}', f'Group={settings["user"]}', f'WorkingDirectory={current}',
            f'EnvironmentFile=/etc/{service}/app.env',
            *(f'Environment={key}={value}' for key, value in sorted(environment(settings, name).items())),
            'ExecStart=' + ' '.join(release_command(settings, current, unit['command'])),
            'Restart=on-failure', 'RestartSec=5', f'LogNamespace={settings["journal"]["namespace"]}',
            f'MemoryMax={unit["memoryMax"]}', f'CPUQuota={unit["cpuQuota"]}',
            *state_directory(settings), *unit_options(settings, unit), *sandbox(settings),
            '', '[Install]', 'WantedBy=multi-user.target', '']
        if settings['backup']:
            lines.insert(lines.index('StartLimitBurst=5') + 1, f'OnFailure={service}-alert@%n.service')
        units[unit_name] = '\n'.join(lines)
    if settings['backup']:
        units.update(render_backup_units(settings))
    return units


def state_directory(settings):
    """Return what gives the app's user /var/lib/SERVICE, unless the settings say something else owns it: systemd hands
    the whole tree there, such as a database server's files, to the unit's user."""
    if not settings.get('stateDirectory', True):
        return []
    return [f'StateDirectory={settings["service"]}', 'StateDirectoryMode=0700']


def unit_options(settings, unit):
    """Return the lines for the settings only some units need."""
    service, lines = settings['service'], []
    current = f'/opt/{service}/current'
    if 'memoryHigh' in unit:
        lines.append(f'MemoryHigh={unit["memoryHigh"]}')
    if unit.get('successExitStatus'):
        lines.append('SuccessExitStatus=' + ' '.join(map(str, unit['successExitStatus'])))
    if 'restartBackoff' in unit:
        lines += [f'RestartSteps={unit["restartBackoff"]["steps"]}',
                  f'RestartMaxDelaySec={unit["restartBackoff"]["maxDelay"]}']
    if unit.get('logMemoryPeak'):
        lines += ['# When a run ends, systemd 255 logs the memory peak it last read, not the run\'s real one.',
                  '# This read, while the run\'s cgroup remains, makes the logged peak real, after a crash too.',
                  f'ExecStopPost=-{SYSTEMCTL} show %n --property=MemoryPeak']
    if unit.get('writable'):
        lines.append('ReadWritePaths=' + ' '.join(f'{current}/{path}' for path in unit['writable']))
    if unit.get('cache'):
        caches = sorted(unit['cache'].items())
        lines += ['CacheDirectory=' + ' '.join(f'{service}/{name}' for name, _ in caches), 'CacheDirectoryMode=0700',
                  'BindPaths=' + ' '.join(f'/var/cache/{service}/{name}:{current}/{path}' for name, path in caches)]
    return lines


def written_directories(settings):
    """Return the directories in a release that its units write or mount a cache at, each after its parents."""
    return sorted({path for unit in settings['units'].values()
                   for path in (*unit.get('writable', []), *unit.get('cache', {}).values())})


def render_backup_units(settings):
    """Return {unit name: text} for the backup jobs, their timers, and the failure alert template."""
    service, backup, user = settings['service'], settings['backup'], backup_user(settings)
    kit, namespace = f'/usr/local/lib/{service}-deploy', settings['journal']['namespace']
    database = backup.get('postgresql', {}).get('unit')
    units = {}

    def job(unit_name, description, command, memory, extra_unit=(), extra_service=()):
        return '\n'.join([
            GENERATED_UNIT + ' from .project-starter.json; each deployment replaces it.',
            '[Unit]', f'Description={service} {description}', 'After=network-online.target',
            'Wants=network-online.target', *extra_unit,
            # As on the app's units, the drop-in hides every other app, and the unit refuses to start without it.
            isolation_assertion(unit_name),
            '', '[Service]', 'Type=oneshot', f'User={user}', f'Group={user}',
            f'EnvironmentFile=/etc/{service}/backup.env', f'ExecStart={PYTHON} -I {kit}/host-job {command}',
            f'LogNamespace={namespace}', f'MemoryMax={memory}', 'CPUQuota=25%', 'Nice=10', *extra_service,
            # Python and restic write no executable memory, whatever the app's runtime.
            *SANDBOX, *STATIC_SANDBOX, ''])

    for name, (description, schedule, limit) in JOBS.items():
        unit_name = f'{service}-{name}.service'
        after = [f'After={database}', f'Requires={database}'] if database and name in (
            'backup', 'restore-check') else []
        if name == 'backup-size':
            # A run that starts during a backup waits until its upload and prune finish.
            after = [f'After={service}-backup.service']
        # Only a SQLite backup, which runs as the app's user, reads the app's state directory.
        state = f'{service} {service}-backup' if name == 'backup' and 'sqlite' in backup else f'{service}-backup'
        units[unit_name] = job(unit_name, description, name, '256M', [*after, f'OnFailure={service}-alert@%n.service'],
                               [f'TimeoutStartSec={limit}', f'StateDirectory={state}', 'StateDirectoryMode=0700'])
        units[f'{service}-{name}.timer'] = '\n'.join([
            GENERATED_UNIT + ' from .project-starter.json; each deployment replaces it.',
            '[Unit]', f'Description={service} {description}', '', '[Timer]', f'OnCalendar={schedule}',
            'RandomizedDelaySec=10m', 'Persistent=true', '', '[Install]', 'WantedBy=timers.target', ''])
    alert = f'{service}-alert@.service'
    # A oneshot has no start timeout by default; three attempts to reach Resend take far less than this.
    units[alert] = job(alert, 'failure alert for %i', 'alert %i', '64M', extra_service=['TimeoutStartSec=5min'])
    return units


def installable(text):
    """Report whether a unit's text has an [Install] section, which systemctl enable needs."""
    return '\n[Install]\n' in text


def generated_units(host):
    """Return {name: text} for the service's units and timers on the host that the kit wrote, which may predate its
    settings and files."""
    units = {}
    directory = host.path(UNIT_DIRECTORY)
    for path in sorted([*directory.glob(host.service + '-*.service'), *directory.glob(host.service + '-*.timer')]):
        try:
            if not path.is_symlink() and (text := path.read_text()).startswith(GENERATED_UNIT):
                units[path.name] = text
        except (OSError, UnicodeDecodeError):
            continue
    return units


def journald_name(settings):
    return f'journald@{settings["journal"]["namespace"]}.conf'


def render_journald(settings):
    journal = settings['journal']
    return '\n'.join([
        f'# Generated by the {BUNDLE} deploy kit from .project-starter.json; each deployment replaces it.',
        f'# The app\'s units log to this namespace: journalctl --namespace={journal["namespace"]}.',
        '[Journal]', f'MaxRetentionSec={journal["retention"]}',
        '# journald deletes a whole file once its first line passes MaxRetentionSec, so each file spans a day.',
        'MaxFileSec=1day', f'SystemMaxUse={journal["maxUse"]}', 'ForwardToSyslog=no', ''])


def hosted_apps(host):
    """Return the host's hosted-apps list: {"shared": {paths, units}, "apps": {name: {paths, units}}}."""
    where = HOSTED_APPS
    try:
        raw = json.loads(host.path(HOSTED_APPS).read_text())
    except (OSError, ValueError) as error:
        raise ValueError(f'Could not read {where}, the hosted-apps list jubishop/vps-infra installs: {error}') from None

    def entry(value, name):
        if not isinstance(value, dict) or set(value) != {'paths', 'units'}:
            raise ValueError(f'{where}: {name} must hold paths and units')
        for path in value['paths'] if isinstance(value['paths'], list) else [None]:
            if not isinstance(path, str) or not HOST_PATH.fullmatch(path) or '..' in path.split('/') or path == '/':
                raise ValueError(f'{where}: {name} must list absolute paths')
        for unit in value['units'] if isinstance(value['units'], list) else [None]:
            if not isinstance(unit, str) or not UNIT.fullmatch(unit):
                raise ValueError(f'{where}: {name} must list unit names')
        return value

    if not isinstance(raw, dict) or set(raw) != {'shared', 'apps'} or not isinstance(raw['apps'], dict):
        raise ValueError(f'{where} must hold shared and apps')
    for name in raw['apps']:
        if not SERVICE.fullmatch(name):
            raise ValueError(f'{where}: app {name!r} is not a lowercase name')
    return {'shared': entry(raw['shared'], 'shared'),
            'apps': {name: entry(value, 'apps.' + name) for name, value in raw['apps'].items()}}


def hidden_paths(apps, service):
    """Return the paths the service's units hide: the shared paths and every other app's."""
    if service not in apps['apps']:
        raise ValueError(f'{HOSTED_APPS} does not list {service}. Add it to jubishop/vps-infra\'s hosted apps, '
                         'so every other app hides it, and install the list.')
    own = set(apps['apps'][service]['paths'])
    paths = set(apps['shared']['paths'])
    for name, app in apps['apps'].items():
        if name != service:
            paths.update(app['paths'])
    return sorted(paths - own)


def other_units(apps, service):
    """Return the units of the shared services and every other app, which a deployment must leave alone."""
    units = set(apps['shared']['units'])
    for name, app in apps['apps'].items():
        if name != service:
            units.update(app['units'])
    return sorted(units)


def isolation_dropin(hidden):
    return '\n'.join([
        f'# Written by the {BUNDLE} isolation generator from {HOSTED_APPS} at each systemd reload.',
        '[Service]', "# Every other hosted app's paths, and the shared ones. '-' ignores a missing path.",
        'InaccessiblePaths=' + ' '.join('-' + path for path in hidden), ''])


def environment_file(path):
    """Return the names an EnvironmentFile= sets to a non-empty value, reading quotes as systemd does."""
    names = set()
    for line in path.read_text().splitlines():
        key, equals, value = line.strip().partition('=')
        if not equals or key.startswith('#'):
            continue
        try:
            words = shlex.split(value)
        except ValueError:
            words = [value]
        if ''.join(words).strip():
            names.add(key.strip())
    return names


def check_backup_environment(host):
    """Stop when /etc/SERVICE/backup.env lacks a value the backup jobs or failure alerts read; name only the names."""
    where = f'/etc/{host.service}/backup.env'
    try:
        present = environment_file(host.path(where))
    except (OSError, UnicodeDecodeError) as error:
        raise ValueError(f'Could not read {where}: {type(error).__name__}. The settings enable backups, so put the '
                         'backup and alert settings there, as docs/vps-service/README.md#backups describes.') from None
    missing = [name for name in BACKUP_ENVIRONMENT if name not in present]
    if missing:
        raise ValueError(f'{where} lacks {", ".join(missing)}. The settings enable backups, so put them there, as '
                         'docs/vps-service/README.md#backups describes.')


def caddy_sites(text):
    """Map each top-level Caddyfile site address to its lines, ignoring comments, blank lines, and indentation."""
    sites, depth, address = {}, 0, None
    for line in (raw.strip() for raw in text.splitlines()):
        if not line or line.startswith('#'):
            continue
        tokens = line.split()
        if depth == 0:
            address = ' '.join(tokens[:-1]) if len(tokens) > 1 and tokens[-1] == '{' else None
            if address:
                sites[address] = []
        elif address:
            sites[address].append(line)
        depth += tokens.count('{') - tokens.count('}')
    return sites

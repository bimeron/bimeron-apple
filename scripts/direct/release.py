"""Local Direct signing inputs, packaged smoke tests and restartable notarization."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import uuid


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def settings():
    path = Path.home() / '.config/bimeron/direct.json'
    require(path.is_file() and path.stat().st_uid == os.getuid() and not path.stat().st_mode & 0o077,
            'Expected private ~/.config/bimeron/direct.json (chmod 600)')
    config = json.loads(path.read_text())
    for name in ('output', 'BIMERON_GO', 'BIMERON_CORE_SOURCE', 'certificate', 'ykman',
                 'HOST_PROFILE', 'EXTENSION_PROFILE'):
        config[name] = Path(config[name]).expanduser().resolve(strict=True)
    return config


def verify_certificate(config, der):
    require(hashlib.sha256(der).hexdigest().upper() == config['sha256']
            and hashlib.sha1(der).hexdigest().upper() == config['SIGN_IDENTITY'],
            'Unexpected Developer ID certificate')


def verify_token(config):
    # CryptoTokenKit can sign by hash even when find-identity returns no identities.
    der = subprocess.check_output([config['ykman'], 'piv', 'certificates', 'export', '-F', 'DER', '9c', '-'],
                                  stdin=subprocess.DEVNULL, timeout=30)
    verify_certificate(config, der)


def verify_signed(path, identity):
    rule = (f'anchor apple generic and certificate leaf = H"{identity}" and '
            'certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    run('codesign', '--verify', '--all-architectures', '--deep', '--strict', '-R=' + rule, path)


def verify_usage_description(bundle):
    contents = bundle / 'Contents'
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    key = 'NSSystemExtensionUsageDescription'
    description = info.get(key)
    require(isinstance(description, str) and description.strip(),
            'Missing or empty system extension usage description: ' + str(bundle))
    for language in ('en', 'ru'):
        table = contents / 'Resources' / (language + '.lproj') / 'InfoPlist.strings'
        require(table.is_file(), 'Missing localized system extension usage description: ' + str(table))
        value = plistlib.loads(table.read_bytes()).get(key)
        require(isinstance(value, str) and value.strip(),
                'Missing or empty localized system extension usage description: ' + str(table))
        if language == 'en':
            require(value == description, 'Default usage description differs from English localization')


def verify_universal(app, identity=None):
    magics = {bytes.fromhex(value) for value in ('feedface', 'feedfacf', 'cafebabe', 'cafebabf')}
    magics |= {value[::-1] for value in magics}
    found = set()
    for path in app.rglob('*'):
        if not path.is_file():
            continue
        with path.open('rb') as stream:
            if stream.read(4) not in magics:
                continue
        found.add(path.relative_to(app))
        arches = subprocess.check_output(['lipo', '-archs', path], text=True).split()
        require(sorted(arches) == ['arm64', 'x86_64'], 'Expected Universal 2: ' + str(path))
        if identity:
            verify_signed(path, identity)
    require(all(Path('Contents/MacOS', name) in found for name in ('Bimeron', 'bimeron-core', 'bimeron-detach'))
            and any(path.name == 'BimeronPacketTunnel' for path in found), 'Missing Direct executable')


def smoke(app, signed):
    require('.build' not in app.resolve().parts, 'Probe must run outside SwiftPM')
    with tempfile.TemporaryDirectory() as work:
        env = dict(HOME=work, CFFIXED_USER_HOME=work, TMPDIR=work, PATH='/usr/bin:/bin')
        mode = '--direct-smoke' if signed else '--direct-smoke-staging'

        def probe(bundle, arch, expected, code=0):
            result = subprocess.run(['/usr/bin/arch', '-' + arch, bundle / 'Contents/MacOS/Bimeron', mode],
                                    cwd=work, env=env, stdout=subprocess.PIPE, text=True, timeout=60)
            require(result.returncode == code and result.stdout.strip() == expected + ' ' + arch,
                    f'Packaged {arch} probe failed (expected {expected}, exit {result.returncode})')
            print(result.stdout.strip())

        for arch in ('arm64', 'x86_64'):
            probe(app, arch, 'admitted' if signed else 'resources')
        if signed:
            copy = Path(work) / app.name
            shutil.copytree(app, copy)
            core = Path('Contents/MacOS/bimeron-core')
            for arch in ('arm64', 'x86_64'):
                run('lipo', app / core, '-thin', arch, '-output', copy / core)
                probe(copy, arch, 'rejected', 2)


def notary(profile, *args):
    return json.loads(subprocess.check_output(['xcrun', 'notarytool', *args, '--keychain-profile', profile,
                                               '--output-format', 'json'], stdin=subprocess.DEVNULL))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def notarize(dmg, profile, resume):
    # Persist intent before the first network call. Resume never invokes submit.
    journal = dmg.parent / 'submission.json'
    if not resume:
        with journal.open('x') as stream:
            json.dump(dict(name=dmg.name, sha256=digest(dmg)), stream)
            stream.flush()
            os.fsync(stream.fileno())
    state = json.loads(journal.read_text())
    require(state['name'] == dmg.name and state['sha256'] == digest(dmg), 'Submission image changed')
    if 'id' not in state:
        if resume:
            matches = [item for item in notary(profile, 'history')['history'] if item['name'] == dmg.name]
            require(len(matches) == 1, 'No unique submission in history. Do not resubmit.')
            result = matches[0]
        else:
            result = notary(profile, 'submit', dmg, '--no-wait')
        state['id'] = str(uuid.UUID(result['id']))
        temp = journal.with_suffix('.tmp')
        temp.write_text(json.dumps(state))
        temp.replace(journal)
    print('Notary submission', state['id'], flush=True)
    result = notary(profile, 'wait', state['id'])
    require(result['id'] == state['id'] and result['status'] == 'Accepted', 'Notarization was not accepted')


def finish(dmg, config, resume, verify_image):
    notarize(dmg, config['NOTARY_PROFILE'], resume)
    # Keep the submitted bytes intact so an interrupted staple can be repeated.
    final = dmg.parent / ('Bimeron-' + config['version'] + '.dmg')
    with tempfile.TemporaryDirectory(dir=dmg.parent) as work:
        candidate = Path(work) / final.name
        shutil.copyfile(dmg, candidate)
        run('xcrun', 'stapler', 'staple', candidate)
        run('xcrun', 'stapler', 'validate', candidate)
        run('spctl', '--assess', '--type', 'open', '--context', 'context:primary-signature', candidate)
        verify_image(candidate, True)
        checksum = digest(candidate)
        if final.exists():
            require(digest(final) == checksum, 'Refusing to overwrite an existing final image')
        else:
            os.link(candidate, final)
    final.with_suffix('.dmg.sha256').write_text(f'{checksum}  {final.name}\n')
    print(final, checksum)

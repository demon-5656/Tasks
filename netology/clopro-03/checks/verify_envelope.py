#!/usr/bin/env python3
"""Exercise AES-256-GCM envelope encryption on the previous assignment's PNG.

This is a local cryptographic check: keys stay in memory, encrypted objects are
written to a fresh temporary directory, and the JSON report contains no keys.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import secrets
import tempfile

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


class KeyUnavailable(Exception):
    pass


class LocalKeyRing:
    def __init__(self):
        self.versions = {}
        self.active = None
        self.rotate()

    def rotate(self):
        version = f'v{len(self.versions) + 1}'
        self.versions[version] = AESGCM.generate_key(bit_length=256)
        self.active = version
        return version

    def encrypt(self, plaintext, context):
        dek = AESGCM.generate_key(bit_length=256)
        data_nonce, key_nonce = secrets.token_bytes(12), secrets.token_bytes(12)
        ciphertext = AESGCM(dek).encrypt(data_nonce, plaintext, context)
        wrapped_key = AESGCM(self.versions[self.active]).encrypt(key_nonce, dek, context)
        return {'key_version': self.active, 'data_nonce': data_nonce,
                'key_nonce': key_nonce, 'wrapped_key': wrapped_key, 'ciphertext': ciphertext}

    def decrypt(self, envelope, context):
        version = envelope['key_version']
        if version not in self.versions:
            raise KeyUnavailable(version)
        dek = AESGCM(self.versions[version]).decrypt(
            envelope['key_nonce'], envelope['wrapped_key'], context)
        return AESGCM(dek).decrypt(envelope['data_nonce'], envelope['ciphertext'], context)


def encode(envelope):
    return json.dumps({k: base64.b64encode(v).decode() if isinstance(v, bytes) else v
                       for k, v in envelope.items()}, sort_keys=True).encode()


def decode(blob):
    obj = json.loads(blob)
    return {k: v if k == 'key_version' else base64.b64decode(v) for k, v in obj.items()}


def denies(call, exception):
    try:
        call()
    except exception:
        return True
    return False


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--input', type=Path, default=Path(__file__).resolve().parents[2] / 'clopro-02/assets/picture.png')
    p.add_argument('--work-dir', type=Path, required=True)
    p.add_argument('--output', type=Path)
    p.add_argument('--format', choices=['json', 'text'], default='text')
    a = p.parse_args()
    plaintext = a.input.read_bytes()
    context = b'clopro/picture.png'
    ring = LocalKeyRing()
    checks = {}
    a.work_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='envelope-', dir=a.work_dir) as temporary:
        directory = Path(temporary)
        old_object = directory / 'picture.png'
        old_object.write_bytes(plaintext)
        # Enabling a default does not transform bytes already in the store.
        default_encryption = ring.encrypt
        checks['legacy_unchanged_after_default_enabled'] = old_object.read_bytes() == plaintext
        new_object = directory / 'new-picture.png'
        new_object.write_bytes(encode(default_encryption(plaintext, b'clopro/new-picture.png')))
        checks['new_upload_encrypted'] = plaintext not in new_object.read_bytes()
        # Explicit rewrite of the old key is the migration step.
        old_object.write_bytes(encode(default_encryption(old_object.read_bytes(), context)))
        stored = old_object.read_bytes()
        envelope = decode(stored)
        restored = ring.decrypt(envelope, context)
        checks['existing_object_reencrypted'] = stored != plaintext and plaintext not in stored
        checks['roundtrip_matches_source'] = restored == plaintext
        changed = dict(envelope)
        changed['ciphertext'] = bytes([envelope['ciphertext'][0] ^ 1]) + envelope['ciphertext'][1:]
        checks['tampered_ciphertext_rejected'] = denies(lambda: ring.decrypt(changed, context), InvalidTag)
        checks['wrong_key_rejected'] = denies(lambda: LocalKeyRing().decrypt(envelope, context), InvalidTag)
        checks['wrong_context_rejected'] = denies(lambda: ring.decrypt(envelope, b'other-bucket/picture.png'), InvalidTag)
        old_version = envelope['key_version']
        new_version = ring.rotate()
        rotated = ring.encrypt(plaintext, context)
        checks['rotation_uses_new_version'] = new_version != old_version and rotated['key_version'] == new_version
        checks['old_version_still_decrypts'] = ring.decrypt(envelope, context) == plaintext
        del ring.versions[old_version]
        checks['missing_old_version_blocks_decrypt'] = denies(lambda: ring.decrypt(envelope, context), KeyUnavailable)
        checks['new_version_remains_readable'] = ring.decrypt(rotated, context) == plaintext
        report = {'algorithm': 'AES-256-GCM envelope encryption', 'key_bits': 256,
                  'source_bytes': len(plaintext), 'ciphertext_bytes': len(envelope['ciphertext']),
                  'source_sha256': hashlib.sha256(plaintext).hexdigest(),
                  'restored_sha256': hashlib.sha256(restored).hexdigest(),
                  'checks': checks, 'passed': all(checks.values())}
        assert report['passed'], report
    report['temporary_objects_removed'] = not directory.exists()
    rendered = json.dumps(report, indent=2) + '\n'
    if a.output:
        a.output.parent.mkdir(parents=True, exist_ok=True)
        a.output.write_text(rendered)
    if a.format == 'json':
        print(rendered, end='')
    else:
        print(report['algorithm'])
        print(f"Source: {report['source_bytes']} bytes; ciphertext: {report['ciphertext_bytes']} bytes")
        print('Source SHA256:  ' + report['source_sha256'])
        print('Restored SHA256:' + report['restored_sha256'])
        for name, result in checks.items():
            print(f"{'PASS' if result else 'FAIL'} {name}")
        print(f"Checks passed: {sum(checks.values())}/{len(checks)}")
        print('Temporary objects removed:', report['temporary_objects_removed'])


if __name__ == '__main__':
    main()

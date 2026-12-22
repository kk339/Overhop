import 'package:overhop_store/overhop_store.dart';
import 'package:test/test.dart';

// The vectors of spec §5.6.4. Every expected value was pre-computed with
// Python hashlib, so these assertions are a regression guard, not a restatement
// of the implementation.
const String fp =
    '580AC9D0BEAB379FEBCE64B56775E4A4C24ECC2993AD974F30176DBF7CF74A07';
const String shaA =
    '9162A3AEC1BC085B75A47FBCD3761B5677DA4A9022E3AE083C52024B7C728752';
const String shaB =
    '971941F4E9A533CD3EB7790A95225D8F4E12914A5423BABBAF6F440C47C6E53E';

const String v1Id =
    '81493CACFE2A732BAFE544B3927CC7F5C7248AEABF3B2D45748DE3CE2F579391';
const String v2Id =
    'BFF096490B522EBBF439DF3452622383C84DF0E0479B4AE31E9789CF90ADF144';

// The V1 body "ni hao, overhop" written with ASCII escapes so this file stays
// pure ASCII.
const String v1Body = '\u4f60\u597d\uff0coverhop';

void main() {
  test('V1 - text/out content key and id', () {
    final contentKey = contentKeyForText(v1Body);
    expect(
      contentKey,
      '9C4FA95CAC98F67A02B1DD1ED2DB9A0B75872D27DBB487C7646667D35D2C9693',
    );
    final id = computeMessageId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      kind: MessageKind.text,
      eventNonce: 'nonce-text-1',
      contentKey: contentKey,
    );
    expect(id, v1Id);
  });

  test('V2 - single file/out', () {
    final id = _fileId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      fileIds: const <String>['file-id-1'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
      ],
    );
    expect(id, v2Id);
  });

  test('V3 - two files, order-invariant', () {
    final forward = _fileId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      fileIds: const <String>['file-id-1', 'file-id-2'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
        FileContentKey(fileName: 'b', size: 9, sha256: shaB),
      ],
    );
    final reversed = _fileId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      fileIds: const <String>['file-id-2', 'file-id-1'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'b', size: 9, sha256: shaB),
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
      ],
    );
    expect(
      forward,
      '30C6FF71677C7AA233A02407C4EB426E6669E5D1516CBB20EF74CEB6B36DAFDC',
    );
    expect(reversed, forward, reason: 'file order must not change the id');
  });

  test('V4 - a different event id yields a different message id', () {
    final id = _fileId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      fileIds: const <String>['file-id-9'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
      ],
    );
    expect(
      id,
      '3A23F4300B7663E72A93E90AE90C724D7C966E21209539D6FA8D9950940318F5',
    );
    expect(id, isNot(v2Id));
  });

  test('V5 - a retry recomputes the identical id', () {
    final first = _fileId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      fileIds: const <String>['file-id-1'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
      ],
    );
    final second = _fileId(
      fingerprint: fp,
      direction: MessageDirection.outgoing,
      fileIds: const <String>['file-id-1'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
      ],
    );
    expect(second, first);
    expect(second, v2Id);
  });

  test('V6 - a lowercase fingerprint is normalised before hashing', () {
    final id = computeMessageId(
      fingerprint: fp.toLowerCase(),
      direction: MessageDirection.outgoing,
      kind: MessageKind.text,
      eventNonce: 'nonce-text-1',
      contentKey: contentKeyForText(v1Body),
    );
    expect(id, v1Id);
  });

  test('V7 - direction participates in the identity', () {
    final id = _fileId(
      fingerprint: fp,
      direction: MessageDirection.incoming,
      fileIds: const <String>['file-id-1'],
      files: const <FileContentKey>[
        FileContentKey(fileName: 'a', size: 9, sha256: shaA),
      ],
    );
    expect(
      id,
      '3DA84D3F8076EF056924CFF736F3D9E3EDDCACC47E9A0EA886F3EC626D37CEC9',
    );
    expect(id, isNot(v2Id));
  });

  test('V8 - an empty fingerprint is still deterministic', () {
    final id = computeMessageId(
      fingerprint: '',
      direction: MessageDirection.outgoing,
      kind: MessageKind.text,
      eventNonce: 'nonce-empty',
      contentKey: contentKeyForText(''),
    );
    expect(
      id,
      '4136A910656420E6DC09FCCF4C26EBCEE8D5EA6A694D0E8FADCC9995D1591A8E',
    );
  });

  test('ids are always 64 uppercase hex characters', () {
    for (final id in <String>[v1Id, v2Id]) {
      expect(id.length, 64);
      expect(RegExp(r'^[0-9A-F]{64}$').hasMatch(id), isTrue);
    }
  });

  test('the deterministic fallback key is used when no hash is declared', () {
    final key = contentKeyForFiles(const <FileContentKey>[
      FileContentKey(fileName: 'report.pdf', size: 42),
    ]);
    expect(key, 'n:report.pdf\u000042');
  });
}

/// Builds a file-message id from its parts.
String _fileId({
  required String fingerprint,
  required MessageDirection direction,
  required List<String> fileIds,
  required List<FileContentKey> files,
}) =>
    computeMessageId(
      fingerprint: fingerprint,
      direction: direction,
      kind: MessageKind.file,
      eventNonce: eventNonceForFiles(fileIds),
      contentKey: contentKeyForFiles(files),
    );

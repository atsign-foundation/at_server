import 'package:at_commons/at_commons.dart';

/// True for atKeys that are always included in sync responses
/// regardless of any caller-supplied regex: encryption shared
/// keys, encryption public keys, and top-level public keys
/// without a namespace (e.g. `public:phone@alice`).
bool alwaysIncludeInSync(String atKey) {
  return (atKey.contains(AtConstants.atEncryptionSharedKey) &&
          RegexUtil.keyType(atKey, false) == KeyType.reservedKey) ||
      atKey.startsWith(AtConstants.atEncryptionPublicKey) ||
      (atKey.startsWith('public:') && !atKey.contains('.'));
}

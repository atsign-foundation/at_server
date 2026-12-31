import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:mocktail/mocktail.dart';

import 'test_utils.dart';

class _MockX509Certificate extends Mock implements X509Certificate {}

/// A socket whose peer presented a certificate with the mocked [subject],
/// and with [commonName] and [sans] in its PEM.
SecureSocket socketPresenting(
    {String subject = 'peer.test',
    String commonName = 'peer.test',
    List<String> sans = const []}) {
  final keyPair = CryptoUtils.generateEcKeyPair();
  final privateKey = keyPair.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem(
      {'CN': commonName}, privateKey, keyPair.publicKey as ECPublicKey);
  final pem =
      X509Utils.generateSelfSignedCertificate(privateKey, csr, 1, sans: sans);
  final certificate = _MockX509Certificate();
  when(() => certificate.pem).thenReturn(pem);
  when(() => certificate.subject).thenReturn('/CN=$subject');
  when(() => certificate.issuer).thenReturn('/CN=$subject');
  when(() => certificate.startValidity).thenReturn(DateTime.timestamp());
  when(() => certificate.endValidity).thenReturn(DateTime.timestamp());
  final socket = MockSecureSocket();
  when(() => socket.peerCertificate).thenReturn(certificate);
  return socket;
}

/// A socket whose peer presented no certificate.
SecureSocket socketPresentingNone() {
  final socket = MockSecureSocket();
  when(() => socket.peerCertificate).thenReturn(null);
  return socket;
}

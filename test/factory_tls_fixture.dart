import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gnsklad/factory_api.dart';
import 'package:gnsklad/warehouse_photos.dart';

const fixtureToken = 'fixture-only-warehouse-authentication-0000000000';
void useFixtureMedia() {
  final ca = Platform.environment['WAREHOUSE_TEST_CA'] ??
      Platform.environment['WAREHOUSE_TEST_CERT']!;
  final context = SecurityContext()..setTrustedCertificates(ca);
  PhotoApi.transport = (path,
          {method = 'GET',
          file,
          jsonBody,
          contentType,
          limit = 8192,
          deadline = const Duration(seconds: 30),
          expectedToken}) =>
      FactoryApi.wire(Uri.parse('https://127.0.0.1:3443'), path, method,
          token: fixtureToken,
          file: file,
          jsonBody: jsonBody,
          contentType: contentType,
          limit: limit,
          deadline: deadline,
          testContext: context);
  addTearDown(() => PhotoApi.transport = FactoryApi.request);
}

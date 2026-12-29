import 'package:dio/dio.dart';

/// Returns the HTTP client for downloads.
///
/// Downloads run one at a time, so a server that stops answering for
/// [silence] must not hold up the ones waiting behind it.
Dio createDownloadDio({Duration silence = const Duration(seconds: 60)}) => Dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: silence,
  ),
);

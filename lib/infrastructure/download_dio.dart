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

/// Whether [e] means the site could not be reached or stopped answering.
bool isConnectionLost(DioException e) => switch (e.type) {
  DioExceptionType.connectionError ||
  DioExceptionType.connectionTimeout ||
  DioExceptionType.sendTimeout ||
  DioExceptionType.receiveTimeout => true,
  _ => false,
};

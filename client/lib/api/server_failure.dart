import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'library_client.dart';

/// Only fixed, user-facing text reaches the UI; never include URLs or tokens.
String serverFailureMessage(Object error) {
  if (error is TimeoutException ||
      error is DioException &&
          (error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.sendTimeout ||
              error.type == DioExceptionType.receiveTimeout)) {
    return '连接服务器超时，请检查网络后重试';
  }
  if (error is LibraryException) {
    final status = error.status;
    if (status == 401) return '登录已过期或未获授权，请重新登录后重试';
    if (status == 403) return '没有访问权限，请检查账号权限后重试';
    if (status != null && status >= 500) {
      return '服务器暂时异常（$status），请稍后重试';
    }
    if (status != null) return '服务器请求失败（$status），请检查服务器设置后重试';
  }
  if (error is SocketException || error is DioException) {
    return '无法连接服务器，请检查网络和服务器地址后重试';
  }
  return '服务器数据无法读取，请稍后重试';
}

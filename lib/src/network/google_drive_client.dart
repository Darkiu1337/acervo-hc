import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:acervo_hc/src/config/google_sync_config.dart';

class GoogleDriveException implements Exception {
  final int? statusCode;
  final String message;

  const GoogleDriveException(this.message, {this.statusCode});

  bool get isUnauthorized => statusCode == 401;

  bool get isNotFound => statusCode == 404;

  @override
  String toString() => 'GoogleDriveException($statusCode): $message';
}

class GoogleDriveFileMeta {
  final String id;
  final String name;
  final DateTime? modifiedTime;
  final int? sizeBytes;

  const GoogleDriveFileMeta({
    required this.id,
    required this.name,
    this.modifiedTime,
    this.sizeBytes,
  });

  factory GoogleDriveFileMeta.fromJson(Map<String, dynamic> json) {
    final String? modifiedRaw = json['modifiedTime'] as String?;
    final dynamic sizeRaw = json['size'];
    return GoogleDriveFileMeta(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      modifiedTime: modifiedRaw != null ? DateTime.tryParse(modifiedRaw) : null,
      sizeBytes: sizeRaw is num ? sizeRaw.toInt() : int.tryParse(sizeRaw?.toString() ?? ''),
    );
  }
}

/// Minimal REST client for Google Drive v3 `appDataFolder`.
class GoogleDriveClient {
  final Dio _dio;

  GoogleDriveClient({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 25),
              receiveTimeout: const Duration(seconds: 60),
              sendTimeout: const Duration(seconds: 60),
            ));

  /// Lists matching sync files in `appDataFolder`, ordered newest first.
  Future<List<GoogleDriveFileMeta>> listSyncFiles({
    required String accessToken,
    required String fileName,
  }) async {
    final String escapedName = fileName.replaceAll("'", "\\'");
    try {
      final Response<dynamic> response = await _dio.get<dynamic>(
        GoogleSyncConfig.driveFilesEndpoint,
        queryParameters: <String, dynamic>{
          'spaces': 'appDataFolder',
          'q': "name = '$escapedName' and trashed = false",
          'fields': 'files(id,name,modifiedTime,size)',
          'orderBy': 'modifiedTime desc',
          'pageSize': 10,
        },
        options: Options(headers: _authHeaders(accessToken)),
      );

      final Map<String, dynamic> data = _decodeJsonMap(response.data);
      final List<dynamic> files = (data['files'] as List<dynamic>?) ?? const <dynamic>[];
      return files
          .whereType<Map>()
          .map((Map item) => GoogleDriveFileMeta.fromJson(Map<String, dynamic>.from(item)))
          .where((GoogleDriveFileMeta meta) => meta.id.isNotEmpty)
          .toList();
    } on DioException catch (e) {
      throw _mapDioError(e, 'Failed to list sync files in Google Drive');
    }
  }

  /// Downloads raw file bytes from `appDataFolder`.
  Future<Uint8List> downloadFileBytes({
    required String accessToken,
    required String fileId,
  }) async {
    try {
      final Response<List<int>> response = await _dio.get<List<int>>(
        '${GoogleSyncConfig.driveFilesEndpoint}/$fileId',
        queryParameters: const <String, dynamic>{'alt': 'media'},
        options: Options(
          headers: _authHeaders(accessToken),
          responseType: ResponseType.bytes,
        ),
      );
      return Uint8List.fromList(response.data ?? const <int>[]);
    } on DioException catch (e) {
      throw _mapDioError(e, 'Failed to download sync file from Google Drive');
    }
  }

  /// Creates or updates the sync file in `appDataFolder`.
  Future<GoogleDriveFileMeta> uploadFileBytes({
    required String accessToken,
    String? existingFileId,
    required String fileName,
    required Uint8List bytes,
    String contentType = 'application/gzip',
  }) async {
    if (existingFileId != null && existingFileId.isNotEmpty) {
      try {
        final Response<dynamic> response = await _dio.patch<dynamic>(
          '${GoogleSyncConfig.driveUploadEndpoint}/$existingFileId',
          queryParameters: const <String, dynamic>{
            'uploadType': 'media',
            'fields': 'id,name,modifiedTime,size',
          },
          data: Stream<List<int>>.fromIterable(<List<int>>[bytes]),
          options: Options(
            headers: <String, dynamic>{
              ..._authHeaders(accessToken),
              'Content-Type': contentType,
              'Content-Length': bytes.length,
            },
          ),
        );
        return GoogleDriveFileMeta.fromJson(_decodeJsonMap(response.data));
      } on DioException catch (e) {
        if (e.response?.statusCode != 404) {
          throw _mapDioError(e, 'Failed to update sync file in Google Drive');
        }
        // File disappeared remotely; fall through and create a new one.
      }
    }

    const String boundary = 'acervo_hc_drive_sync_boundary_v1';
    final String metadataJson = jsonEncode(<String, dynamic>{
      'name': fileName,
      'parents': <String>['appDataFolder'],
    });

    final BytesBuilder builder = BytesBuilder(copy: false);
    builder.add(utf8.encode('--$boundary\r\n'));
    builder.add(utf8.encode('Content-Type: application/json; charset=UTF-8\r\n\r\n'));
    builder.add(utf8.encode('$metadataJson\r\n'));
    builder.add(utf8.encode('--$boundary\r\n'));
    builder.add(utf8.encode('Content-Type: $contentType\r\n\r\n'));
    builder.add(bytes);
    builder.add(utf8.encode('\r\n--$boundary--\r\n'));
    final Uint8List multipartBody = builder.takeBytes();

    try {
      final Response<dynamic> response = await _dio.post<dynamic>(
        GoogleSyncConfig.driveUploadEndpoint,
        queryParameters: const <String, dynamic>{
          'uploadType': 'multipart',
          'fields': 'id,name,modifiedTime,size',
        },
        data: Stream<List<int>>.fromIterable(<List<int>>[multipartBody]),
        options: Options(
          headers: <String, dynamic>{
            ..._authHeaders(accessToken),
            'Content-Type': 'multipart/related; boundary=$boundary',
            'Content-Length': multipartBody.length,
          },
        ),
      );
      return GoogleDriveFileMeta.fromJson(_decodeJsonMap(response.data));
    } on DioException catch (e) {
      throw _mapDioError(e, 'Failed to create sync file in Google Drive');
    }
  }

  /// Deletes a file from `appDataFolder`.
  Future<void> deleteFile({
    required String accessToken,
    required String fileId,
  }) async {
    try {
      await _dio.delete<dynamic>(
        '${GoogleSyncConfig.driveFilesEndpoint}/$fileId',
        options: Options(headers: _authHeaders(accessToken)),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        return;
      }
      throw _mapDioError(e, 'Failed to delete sync file from Google Drive');
    }
  }

  static Map<String, String> _authHeaders(String accessToken) => <String, String>{
        'Authorization': 'Bearer $accessToken',
      };

  static Map<String, dynamic> _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    if (raw is String && raw.isNotEmpty) {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    }
    return <String, dynamic>{};
  }

  static GoogleDriveException _mapDioError(DioException e, String fallback) {
    final int? status = e.response?.statusCode;
    String detail = fallback;
    try {
      final Map<String, dynamic> data = _decodeJsonMap(e.response?.data);
      final dynamic err = data['error'];
      if (err is Map && err['message'] != null) {
        detail = err['message'].toString();
      } else if (e.message != null && e.message!.isNotEmpty) {
        detail = e.message!;
      }
    } catch (_) {
      if (e.message != null && e.message!.isNotEmpty) {
        detail = e.message!;
      }
    }
    return GoogleDriveException(detail, statusCode: status);
  }
}

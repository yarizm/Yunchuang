import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../utils/font_utils.dart';

typedef FontBytesRegistrar = Future<void> Function(
  String familyName,
  Uint8List bytes,
);

class CustomFontException implements Exception {
  final String message;

  const CustomFontException(this.message);

  @override
  String toString() => message;
}

class CustomFontEntry {
  final String familyName;
  final String displayName;
  final String fileName;
  final String filePath;

  const CustomFontEntry({
    required this.familyName,
    required this.displayName,
    required this.fileName,
    required this.filePath,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomFontEntry &&
          other.familyName == familyName &&
          other.fileName == fileName;

  @override
  int get hashCode => Object.hash(familyName, fileName);
}

/// 管理用户导入的本地 `.ttf` / `.otf` 字体文件，并通过 Flutter [FontLoader]
/// 动态注册到引擎，供阅读器正文字体选择使用。
class CustomFontService {
  static const directoryName = 'fonts';
  static const maxFontBytes = 30 * 1024 * 1024;
  static const allowedExtensions = {'.ttf', '.otf'};

  static final Set<String> _globalLoadedFamilies = <String>{};

  final Directory _documentsDirectory;
  final FontBytesRegistrar _registrar;
  final Set<String> _loadedFamilies;

  CustomFontService(
    this._documentsDirectory, {
    FontBytesRegistrar? registrar,
    Set<String>? loadedFamilies,
  })  : _registrar = registrar ?? _defaultRegisterFont,
        _loadedFamilies = loadedFamilies ?? _globalLoadedFamilies;

  Directory get directory =>
      Directory(p.join(_documentsDirectory.path, directoryName));

  static Future<void> _defaultRegisterFont(
    String familyName,
    Uint8List bytes,
  ) async {
    final loader = FontLoader(familyName)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  }

  /// 列出已导入的所有本地字体，按显示名排序并按 `familyName`（大小写不敏感）去重。
  Future<List<CustomFontEntry>> listFonts() async {
    if (!await directory.exists()) return const [];
    final files = <File>[];
    await for (final entity in directory.list()) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!allowedExtensions.contains(ext)) continue;
      files.add(entity);
    }
    files.sort(
      (a, b) => p
          .basename(a.path)
          .toLowerCase()
          .compareTo(p.basename(b.path).toLowerCase()),
    );
    final entries = <CustomFontEntry>[];
    final seenFamilies = <String>{};
    for (final entity in files) {
      final fileName = p.basename(entity.path);
      final base = p.basenameWithoutExtension(fileName).trim();
      if (base.isEmpty) continue;
      final familyName = '${FontUtils.customFamilyPrefix}$base';
      if (!seenFamilies.add(familyName.toLowerCase())) continue;
      entries.add(
        CustomFontEntry(
          familyName: familyName,
          displayName: base,
          fileName: fileName,
          filePath: entity.path,
        ),
      );
    }
    entries.sort((a, b) => a.displayName.compareTo(b.displayName));
    return entries;
  }

  /// 导入一个 `.ttf` / `.otf` 字体文件到应用目录并立即注册到引擎。
  Future<CustomFontEntry> importFont(File source) async {
    final ext = p.extension(source.path).toLowerCase();
    if (!allowedExtensions.contains(ext)) {
      throw CustomFontException('仅支持 .ttf 和 .otf 字体文件（当前：$ext）');
    }
    if (!await source.exists()) {
      throw const CustomFontException('字体文件不存在');
    }
    final length = await source.length();
    if (length <= 0) {
      throw const CustomFontException('字体文件为空');
    }
    if (length > maxFontBytes) {
      final mb = (maxFontBytes / 1024 / 1024).round();
      throw CustomFontException('字体文件超过 $mb MB 上限');
    }

    final bytes = await source.readAsBytes();
    if (!_hasValidFontHeader(bytes)) {
      throw const CustomFontException('文件内容不是有效的 TTF / OTF 字体');
    }
    await directory.create(recursive: true);

    final rawBase = p.basenameWithoutExtension(source.path);
    final sanitizedBase = _sanitizeBaseName(rawBase);
    final fileName = _resolveUniqueFileName(sanitizedBase, ext);
    final destPath = p.join(directory.path, fileName);
    await File(destPath).writeAsBytes(bytes, flush: true);

    final finalBase = p.basenameWithoutExtension(fileName);
    final entry = CustomFontEntry(
      familyName: '${FontUtils.customFamilyPrefix}$finalBase',
      displayName: finalBase,
      fileName: fileName,
      filePath: destPath,
    );
    await _register(entry.familyName, bytes, force: true);
    return entry;
  }

  Future<void> loadFont(CustomFontEntry entry) async {
    if (_loadedFamilies.contains(entry.familyName)) return;
    final file = File(entry.filePath);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    if (!_hasValidFontHeader(bytes)) return;
    await _register(entry.familyName, bytes);
  }

  /// 应用启动时注册全部已导入字体；单个损坏文件不影响其余字体与启动流程。
  Future<List<CustomFontEntry>> loadAllInstalledFonts() async {
    final fonts = await listFonts();
    for (final entry in fonts) {
      try {
        await loadFont(entry);
      } catch (_) {
        // 单个损坏字体文件跳过，避免阻塞启动。
      }
    }
    return fonts;
  }

  Future<void> deleteFont(CustomFontEntry entry) async {
    if (entry.fileName != p.basename(entry.fileName)) return;
    final target = File(p.join(directory.path, entry.fileName));
    if (await target.exists()) {
      await target.delete();
    }
    _loadedFamilies.remove(entry.familyName);
  }

  Future<void> _register(
    String familyName,
    Uint8List bytes, {
    bool force = false,
  }) async {
    if (!force && _loadedFamilies.contains(familyName)) return;
    await _registrar(familyName, bytes);
    _loadedFamilies.add(familyName);
  }

  String _resolveUniqueFileName(String base, String ext) {
    final existingStems = <String>{};
    if (directory.existsSync()) {
      for (final entity in directory.listSync()) {
        if (entity is! File) continue;
        final entityExt = p.extension(entity.path).toLowerCase();
        if (!allowedExtensions.contains(entityExt)) continue;
        existingStems
            .add(p.basenameWithoutExtension(entity.path).trim().toLowerCase());
      }
    }
    var stem = base;
    var suffix = 2;
    while (existingStems.contains(stem.toLowerCase()) ||
        File(p.join(directory.path, '$stem$ext')).existsSync()) {
      stem = '${base}_$suffix';
      suffix++;
    }
    return '$stem$ext';
  }

  static bool _hasValidFontHeader(Uint8List bytes) {
    if (bytes.length < 4) return false;
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    final b3 = bytes[3];
    // TrueType (\x00\x01\x00\x00)
    if (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) return true;
    // OpenType CFF ("OTTO")
    if (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F) return true;
    // Apple TrueType ("true")
    if (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) return true;
    // PostScript Type 1 sfnt ("typ1")
    if (b0 == 0x74 && b1 == 0x79 && b2 == 0x70 && b3 == 0x31) return true;
    // TrueType Collection ("ttcf")
    if (b0 == 0x74 && b1 == 0x74 && b2 == 0x63 && b3 == 0x66) return true;
    return false;
  }

  static String _sanitizeBaseName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'custom_font';
    }
    return cleaned.length > 64 ? cleaned.substring(0, 64).trim() : cleaned;
  }
}

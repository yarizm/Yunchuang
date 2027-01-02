import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// 书摘卡片内置纸张与配色风格。
enum QuoteCardTheme {
  xuanPaper(
    label: '宣纸米白',
    background: Color(0xFFFBF7EE),
    border: Color(0xFFE7DEC9),
    text: Color(0xFF231F1B),
    secondaryText: Color(0xFF6E6254),
    accent: Color(0xFFB83B2A),
    commentaryBg: Color(0xFFF2EAD9),
  ),
  inkNight(
    label: '暗夜墨笺',
    background: Color(0xFF181C24),
    border: Color(0xFF2E3545),
    text: Color(0xFFEAE5DC),
    secondaryText: Color(0xFF9EA6B5),
    accent: Color(0xFFD7A96D),
    commentaryBg: Color(0xFF222834),
  ),
  matchaEye(
    label: '豆绿护眼',
    background: Color(0xFFEAF2E7),
    border: Color(0xFFCDE0C7),
    text: Color(0xFF1E2D23),
    secondaryText: Color(0xFF546E5C),
    accent: Color(0xFF3A7B56),
    commentaryBg: Color(0xFFDFEBDA),
  ),
  mistBlue(
    label: '青灰素笺',
    background: Color(0xFFEEF2F6),
    border: Color(0xFFD5DFEA),
    text: Color(0xFF1E293B),
    secondaryText: Color(0xFF5B6B82),
    accent: Color(0xFF475569),
    commentaryBg: Color(0xFFE3E9F0),
  );

  final String label;
  final Color background;
  final Color border;
  final Color text;
  final Color secondaryText;
  final Color accent;
  final Color commentaryBg;

  const QuoteCardTheme({
    required this.label,
    required this.background,
    required this.border,
    required this.text,
    required this.secondaryText,
    required this.accent,
    required this.commentaryBg,
  });
}

/// 打开书摘金句卡片预览与导出面板（支持切换风格、PNG 分享/另存为、纯文本复制）。
Future<void> showQuoteCardSheet(
  BuildContext context, {
  required String quote,
  String? commentary,
  required String bookTitle,
  String? author,
  String? chapterTitle,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => QuoteCardSheet(
      quote: quote,
      commentary: commentary,
      bookTitle: bookTitle,
      author: author,
      chapterTitle: chapterTitle,
    ),
  );
}

class QuoteCardSheet extends StatefulWidget {
  final String quote;
  final String? commentary;
  final String bookTitle;
  final String? author;
  final String? chapterTitle;

  const QuoteCardSheet({
    super.key,
    required this.quote,
    this.commentary,
    required this.bookTitle,
    this.author,
    this.chapterTitle,
  });

  @override
  State<QuoteCardSheet> createState() => _QuoteCardSheetState();
}

class _QuoteCardSheetState extends State<QuoteCardSheet> {
  final GlobalKey _cardBoundaryKey = GlobalKey();
  final GlobalKey _shareButtonKey = GlobalKey();
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  QuoteCardTheme _cardTheme = QuoteCardTheme.xuanPaper;
  bool _showCommentary = true;
  bool _showChapter = true;
  bool _exporting = false;

  bool get _hasCommentary =>
      widget.commentary != null && widget.commentary!.trim().isNotEmpty;

  bool get _hasChapter =>
      widget.chapterTitle != null && widget.chapterTitle!.trim().isNotEmpty;

  void _showSnackBar(String message) {
    final messenger =
        _messengerKey.currentState ?? ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<Uint8List?> _renderPngBytes() async {
    var renderObject = _cardBoundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return null;
    if (renderObject.debugNeedsPaint) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
      renderObject = _cardBoundaryKey.currentContext?.findRenderObject();
      if (renderObject is! RenderRepaintBoundary) return null;
    }
    final size = renderObject.size;
    if (size.isEmpty) return null;
    const maxSidePx = 4096.0;
    const maxTotalPixels = 12000000.0;
    final longestSide = math.max(size.width, size.height);
    final area = size.width * size.height;
    var pixelRatio = 3.0;
    if (longestSide > 0) {
      pixelRatio = math.min(pixelRatio, maxSidePx / longestSide);
    }
    if (area > 0) {
      pixelRatio = math.min(pixelRatio, math.sqrt(maxTotalPixels / area));
    }
    pixelRatio = pixelRatio.clamp(1.0, 3.0).toDouble();

    final image = await renderObject.toImage(pixelRatio: pixelRatio);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  static String _truncateUtf16Safe(String input, int maxCodeUnits) {
    if (input.length <= maxCodeUnits) return input;
    var end = maxCodeUnits;
    if (end > 0) {
      final last = input.codeUnitAt(end - 1);
      if (last >= 0xD800 && last <= 0xDBFF) {
        end -= 1;
      }
    }
    return input.substring(0, end);
  }

  String _suggestedFileName() {
    final cleaned = widget.bookTitle
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n]+'), '_')
        .trim();
    final safeBook = _truncateUtf16Safe(cleaned, 40).trim();
    final base = safeBook.isEmpty ? 'quote_card' : '${safeBook}_书摘';
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return '${base}_$stamp.png';
  }

  Future<Directory> _ensureShareTempDir() async {
    final tempDir = await getTemporaryDirectory();
    final cardsDir = Directory(p.join(tempDir.path, 'quote_cards'));
    if (!await cardsDir.exists()) {
      await cardsDir.create(recursive: true);
    }
    unawaited(_pruneOldShareCards(cardsDir));
    return cardsDir;
  }

  Future<void> _pruneOldShareCards(Directory cardsDir) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      await for (final entity in cardsDir.list()) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.png')) {
          continue;
        }
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete();
        }
      }
    } catch (_) {
      // 清理临时缓存失败不影响分享主流程。
    }
  }

  Rect? _shareOriginRect() {
    final box = _shareButtonKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    return topLeft & box.size;
  }

  Future<void> _shareCard() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _renderPngBytes();
      if (bytes == null || bytes.isEmpty) {
        throw StateError('生成图片失败，请稍后重试');
      }
      final cardsDir = await _ensureShareTempDir();
      final outPath = p.join(cardsDir.path, _suggestedFileName());
      await File(outPath).writeAsBytes(bytes, flush: true);
      await Share.shareXFiles(
        [XFile(outPath, mimeType: 'image/png')],
        text: '摘自《${widget.bookTitle}》',
        sharePositionOrigin: _shareOriginRect(),
      );
    } catch (error) {
      if (!mounted) return;
      _showSnackBar('分享书摘卡片失败：$error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _saveCardToFile() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _renderPngBytes();
      if (bytes == null || bytes.isEmpty) {
        throw StateError('生成图片失败，请稍后重试');
      }
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: '保存书摘卡片',
        fileName: _suggestedFileName(),
        type: FileType.custom,
        allowedExtensions: const ['png'],
      );
      if (savePath == null || savePath.trim().isEmpty) return;
      final normalized =
          savePath.toLowerCase().endsWith('.png') ? savePath : '$savePath.png';
      await File(normalized).writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      _showSnackBar('已保存书摘图片：${p.basename(normalized)}');
    } catch (error) {
      if (!mounted) return;
      _showSnackBar('保存书摘卡片失败：$error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _copyQuoteText() async {
    final buffer = StringBuffer()..writeln('「${widget.quote.trim()}」');
    if (_hasCommentary && _showCommentary) {
      buffer
        ..writeln()
        ..writeln('批注：${widget.commentary!.trim()}');
    }
    final meta = StringBuffer('——《${widget.bookTitle}》');
    if (widget.author != null && widget.author!.trim().isNotEmpty) {
      meta.write(' · ${widget.author!.trim()}');
    }
    if (_hasChapter && _showChapter) {
      meta.write('（${widget.chapterTitle!.trim()}）');
    }
    buffer
      ..writeln()
      ..write(meta.toString());

    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    if (!mounted) return;
    _showSnackBar('已复制书摘文字');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    final supportsSystemShare = !Platform.isLinux;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      child: ScaffoldMessenger(
        key: _messengerKey,
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: Scaffold(
            backgroundColor: theme.colorScheme.surface,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                  child: Row(
                    children: [
                      Icon(
                        Icons.style_outlined,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '书摘金句卡片',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: RepaintBoundary(
                              key: _cardBoundaryKey,
                              child: _QuoteCardCanvas(
                                cardTheme: _cardTheme,
                                quote: widget.quote.trim(),
                                commentary: _hasCommentary && _showCommentary
                                    ? widget.commentary!.trim()
                                    : null,
                                bookTitle: widget.bookTitle.trim(),
                                author: widget.author?.trim(),
                                chapterTitle: _hasChapter && _showChapter
                                    ? widget.chapterTitle!.trim()
                                    : null,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '纸张风格',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final option in QuoteCardTheme.values)
                              ChoiceChip(
                                key: ValueKey('quote-theme-${option.name}'),
                                avatar: Container(
                                  width: 14,
                                  height: 14,
                                  decoration: BoxDecoration(
                                    color: option.background,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: option.accent,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                                label: Text(option.label),
                                selected: _cardTheme == option,
                                onSelected: (_) =>
                                    setState(() => _cardTheme = option),
                              ),
                          ],
                        ),
                        if (_hasCommentary || _hasChapter) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              if (_hasCommentary)
                                FilterChip(
                                  key: const Key('quote-toggle-commentary'),
                                  label: const Text('包含我的批注'),
                                  selected: _showCommentary,
                                  onSelected: (v) =>
                                      setState(() => _showCommentary = v),
                                ),
                              if (_hasChapter)
                                FilterChip(
                                  key: const Key('quote-toggle-chapter'),
                                  label: const Text('显示章节名'),
                                  selected: _showChapter,
                                  onSelected: (v) =>
                                      setState(() => _showChapter = v),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.end,
                          children: [
                            TextButton.icon(
                              key: const Key('quote-copy-text-button'),
                              onPressed: _exporting ? null : _copyQuoteText,
                              icon: const Icon(Icons.copy_rounded, size: 18),
                              label: const Text('复制文字'),
                            ),
                            if (isDesktop && !supportsSystemShare)
                              FilledButton.icon(
                                key: const Key('quote-save-png-button'),
                                onPressed: _exporting ? null : _saveCardToFile,
                                icon: _exporting
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.save_alt_rounded,
                                        size: 18,
                                      ),
                                label: Text(_exporting ? '生成中…' : '保存 PNG'),
                              )
                            else if (isDesktop)
                              OutlinedButton.icon(
                                key: const Key('quote-save-png-button'),
                                onPressed: _exporting ? null : _saveCardToFile,
                                icon: const Icon(
                                  Icons.save_alt_rounded,
                                  size: 18,
                                ),
                                label: const Text('保存 PNG'),
                              ),
                            if (supportsSystemShare)
                              FilledButton.icon(
                                key: _shareButtonKey,
                                onPressed: _exporting ? null : _shareCard,
                                icon: _exporting
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.share_rounded, size: 18),
                                label: Text(_exporting ? '生成中…' : '分享卡片'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QuoteCardCanvas extends StatelessWidget {
  final QuoteCardTheme cardTheme;
  final String quote;
  final String? commentary;
  final String bookTitle;
  final String? author;
  final String? chapterTitle;

  const _QuoteCardCanvas({
    required this.cardTheme,
    required this.quote,
    this.commentary,
    required this.bookTitle,
    this.author,
    this.chapterTitle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(26, 26, 26, 22),
      decoration: BoxDecoration(
        color: cardTheme.background,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardTheme.border, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                '“',
                style: TextStyle(
                  fontSize: 44,
                  height: 0.85,
                  fontWeight: FontWeight.w700,
                  color: cardTheme.accent.withValues(alpha: 0.85),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  border: Border.all(
                    color: cardTheme.accent.withValues(alpha: 0.55),
                  ),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '芸窗 · 摘录',
                  style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w600,
                    color: cardTheme.accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            quote,
            style: TextStyle(
              fontSize: 16.5,
              height: 1.85,
              letterSpacing: 0.3,
              color: cardTheme.text,
            ),
          ),
          if (commentary != null && commentary!.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: cardTheme.commentaryBg,
                borderRadius: BorderRadius.circular(10),
                border: Border(
                  left: BorderSide(color: cardTheme.accent, width: 2.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '批注',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: cardTheme.accent,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    commentary!,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.65,
                      color: cardTheme.text.withValues(alpha: 0.9),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          Container(height: 1, color: cardTheme.border),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '《$bookTitle》',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: cardTheme.text,
                      ),
                    ),
                    if ((author != null && author!.isNotEmpty) ||
                        (chapterTitle != null && chapterTitle!.isNotEmpty)) ...[
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (author != null && author!.isNotEmpty) author!,
                          if (chapterTitle != null && chapterTitle!.isNotEmpty)
                            chapterTitle!,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cardTheme.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

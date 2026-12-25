import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models/html_text_document.dart';

/// Converts HTML into selectable spans whose plain text exactly matches
/// [parseHtmlTextDocument]. The owner must dispose recognizers added to
/// [recognizers].
List<InlineSpan> htmlToTextSpans(
  String html, {
  required double baseFontSize,
  double paragraphSpacing = 0,
  ValueChanged<HtmlTextLink>? onLinkTap,
  ValueChanged<String>? onImageTap,
  List<GestureRecognizer>? recognizers,
}) {
  return htmlDocumentToTextSpans(
    parseHtmlTextDocument(html),
    baseFontSize: baseFontSize,
    paragraphSpacing: paragraphSpacing,
    onLinkTap: onLinkTap,
    onImageTap: onImageTap,
    recognizers: recognizers,
  );
}

List<InlineSpan> htmlDocumentToTextSpans(
  HtmlTextDocument document, {
  required double baseFontSize,
  double paragraphSpacing = 0,
  ValueChanged<HtmlTextLink>? onLinkTap,
  ValueChanged<String>? onImageTap,
  List<GestureRecognizer>? recognizers,
}) {
  final linkRecognizers = <HtmlTextLink, TapGestureRecognizer>{};

  GestureRecognizer? recognizerFor(HtmlTextSegment segment) {
    if (segment.link != null && onLinkTap != null) {
      return linkRecognizers.putIfAbsent(segment.link!, () {
        final recognizer = TapGestureRecognizer()
          ..onTap = () => onLinkTap(segment.link!);
        recognizers?.add(recognizer);
        return recognizer;
      });
    }
    if (segment.imageSrc != null && onImageTap != null) {
      final src = segment.imageSrc!;
      final recognizer = TapGestureRecognizer()..onTap = () => onImageTap(src);
      recognizers?.add(recognizer);
      return recognizer;
    }
    return null;
  }

  return [
    for (final segment in document.segments)
      BuilderSpan._build(
        segment: segment,
        baseFontSize: baseFontSize,
        paragraphSpacing: paragraphSpacing,
        recognizer: recognizerFor(segment),
        clickableImage: segment.link == null &&
            segment.imageSrc != null &&
            onImageTap != null,
      ),
  ];
}

abstract final class BuilderSpan {
  static TextSpan _build({
    required HtmlTextSegment segment,
    required double baseFontSize,
    required double paragraphSpacing,
    required GestureRecognizer? recognizer,
    required bool clickableImage,
  }) {
    final underlined = segment.link != null || clickableImage;
    return TextSpan(
      text: segment.text,
      recognizer: recognizer,
      style: TextStyle(
        fontSize: _fontSizeForSegment(
          segment,
          baseFontSize,
          paragraphSpacing,
        ),
        fontWeight: segment.bold ? FontWeight.bold : null,
        fontStyle: segment.italic ? FontStyle.italic : null,
        decoration: underlined ? TextDecoration.underline : null,
        decorationThickness: underlined ? 1.2 : null,
      ),
    );
  }
}

double _fontSizeForSegment(
  HtmlTextSegment segment,
  double baseFontSize,
  double paragraphSpacing,
) {
  final onlyBreaks =
      segment.text.isNotEmpty && segment.text.replaceAll('\n', '').isEmpty;
  if (onlyBreaks && paragraphSpacing > 0) {
    return baseFontSize + paragraphSpacing;
  }
  return baseFontSize * segment.fontScale;
}

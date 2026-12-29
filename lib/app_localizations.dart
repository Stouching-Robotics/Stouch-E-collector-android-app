import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'messages_en.dart';

/// Translate presentation only. Device identifiers, commands and saved logs
/// retain their original values. Chinese messages are stable catalog IDs.
class AppStrings {
  const AppStrings(this.locale);
  final Locale locale;
  static const delegate = _AppStringsDelegate();
  static const supportedLocales = [Locale('en'), Locale('zh')];
  static AppStrings of(BuildContext context) =>
      Localizations.of<AppStrings>(context, AppStrings) ??
      const AppStrings(Locale('en'));

  String text(String message) {
    if (locale.languageCode == 'zh' ||
        !RegExp(r'[\u4e00-\u9fff]').hasMatch(message)) {
      return message;
    }
    // A path is user data, even when its filename contains a catalog phrase.
    if (message.startsWith('/')) return message;
    final exact = englishMessages[message];
    if (exact != null) return exact;
    if (message.contains('\n')) return message.split('\n').map(text).join('\n');
    final logLine = RegExp(
      r'^(\d{2}:\d{2}:\d{2}\s+)(.*)$',
      dotAll: true,
    ).firstMatch(message);
    if (logLine != null) return '${logLine[1]}${text(logLine[2]!)}';
    for (final template in _templates) {
      final match = template.pattern.firstMatch(message);
      if (match == null) continue;
      return template.english.replaceAllMapped(
        RegExp(r'\{(\d+)\}'),
        (m) => text(match.group(int.parse(m[1]!) + 1) ?? ''),
      );
    }
    // Compound board labels (e.g. "左手套 · 就绪") reuse the same catalog.
    return message.replaceAllMapped(
      _phrases,
      (match) => englishMessages[match[0]]!,
    );
  }

  static final _templates = englishTemplates.entries
      .map(_MessageTemplate.new)
      .toList();
  static final _phrases = RegExp(
    (englishMessages.keys.toList()
          ..sort((a, b) => b.length.compareTo(a.length)))
        .map(RegExp.escape)
        .join('|'),
  );
}

class _MessageTemplate {
  _MessageTemplate(MapEntry<String, String> entry) : english = entry.value {
    final parts = entry.key.split(RegExp(r'\{\d+\}'));
    pattern = RegExp(
      '^${parts.map(RegExp.escape).join('(.*?)')}\$',
      dotAll: true,
    );
  }
  final String english;
  late final RegExp pattern;
}

class _AppStringsDelegate extends LocalizationsDelegate<AppStrings> {
  const _AppStringsDelegate();
  @override
  bool isSupported(Locale locale) => ['en', 'zh'].contains(locale.languageCode);
  @override
  Future<AppStrings> load(Locale locale) =>
      SynchronousFuture(AppStrings(locale));
  @override
  bool shouldReload(_AppStringsDelegate old) => false;
}

/// A localized display label; the underlying status/model remains untouched.
class TrText extends StatelessWidget {
  const TrText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
    this.softWrap,
    this.semanticsLabel,
  });
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;
  final String? semanticsLabel;
  @override
  Widget build(BuildContext context) => Text(
    AppStrings.of(context).text(data),
    style: style,
    textAlign: textAlign,
    maxLines: maxLines,
    overflow: overflow,
    softWrap: softWrap,
    semanticsLabel: semanticsLabel == null
        ? null
        : AppStrings.of(context).text(semanticsLabel!),
  );
}

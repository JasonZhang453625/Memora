import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../../shared/utils/url_helpers.dart';

/// A public note's own text and cover. Never substitute recommendations,
/// comments or the text of the site's login / app-only screens.
class XiaohongshuNote {
  final String title;
  final String content;
  final String? cover;

  const XiaohongshuNote._(this.title, this.content, this.cover);

  static XiaohongshuNote? parse(String body, String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !isXiaohongshuHost(uri.host)) return null;
    final id = _path.firstMatch(uri.path)?.group(1);
    if (id == null && !isXhsShortHost(uri.host)) return null;

    final doc = html.parse(body);
    final state = _initialState(doc);
    final mobile = switch (state['noteData']) {
      {'data': {'noteData': final Map value}} => value,
      _ => const {},
    };
    final desktop = _map(state['note']);
    final details = _map(desktop['noteDetailMap']);
    final key =
        id ??
        desktop['firstNoteId'] ??
        (details.length == 1 ? details.keys.first : null);
    final note = mobile.isNotEmpty ? mobile : _map(_map(details[key])['note']);
    final actualId = _text(note['noteId']);
    if (actualId.isNotEmpty && key != null && actualId != key) return null;
    if (details.isNotEmpty && note.isEmpty) return null;

    var title = _text(note['title']);
    var desc = _text(note['desc']);
    if (desc.isEmpty) {
      final element = doc.querySelector(
        '#detail-desc, .note-desc-text-opt, .note-content .desc',
      );
      if (element != null) {
        for (final noise in element.querySelectorAll(
          'script, style, noscript',
        )) {
          noise.remove();
        }
        for (final br in element.querySelectorAll('br')) {
          br.replaceWith(Text('\n'));
        }
        desc = element.text.trim();
        if (title.isEmpty) {
          title = _text(
            doc.querySelector('#detail-title, .note-content .title')?.text,
          );
        }
      }
    }
    // A generic <title> or <body> often describes the platform, not the post.
    if (title.isEmpty && desc.isEmpty) return null;
    desc = desc.replaceAllMapped(
      RegExp(r'#([^#\n]+)\[话题\]#'),
      (match) => '#${match[1]}',
    );
    final content = [
      title,
      if (desc != title) desc,
    ].where((line) => line.isNotEmpty).join('\n\n');
    if (title.isEmpty) {
      title = String.fromCharCodes(desc.split('\n').first.runes.take(48));
    }
    final images = note['imageList'];
    final first = images is List && images.isNotEmpty ? images.first : null;
    final cover =
        _cover(first) ??
        _cover(note['cover']) ??
        _imageUrl(
          doc.querySelector('meta[property="og:image"]')?.attributes['content'],
        );
    return XiaohongshuNote._(title, content, cover);
  }

  static final _path = RegExp(
    r'^/(?:explore|discovery/item|user/profile/[^/]+)/([a-zA-Z0-9]+)/?$',
  );

  static String? noteId(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !isXiaohongshuHost(uri.host)) return null;
    return _path.firstMatch(uri.path)?.group(1);
  }
}

String _text(Object? value) => value is String ? value.trim() : '';
Map _map(Object? value) => value is Map ? value : const {};

final _assignment = RegExp(r'^\s*window\.__INITIAL_STATE__\s*=\s*');
final _jsTokens = RegExp(r'"(?:[^"\\]|\\.)*"|\bundefined\b');

Map _initialState(Document doc) {
  for (final script in doc.querySelectorAll('script')) {
    final source = script.text;
    final marker = _assignment.firstMatch(source);
    if (marker == null) continue;
    var data = source.substring(marker.end).trimRight();
    if (data.endsWith(';')) data = data.substring(0, data.length - 1);
    // The page embeds JavaScript object literals. Decode data only, leaving
    // quoted words (including the literal string "undefined") untouched.
    if (data.contains('undefined')) {
      data = data.replaceAllMapped(
        _jsTokens,
        (m) => m[0] == 'undefined' ? 'null' : m[0]!,
      );
    }
    try {
      return _map(jsonDecode(data));
    } on FormatException {
      // A rendered note element may still be available in the WebView.
    }
  }
  return const {};
}

String? _cover(Object? image) {
  final item = _map(image);
  final direct = _imageUrl(item['urlDefault']) ?? _imageUrl(item['url']);
  if (direct != null) return direct;
  final variants = item['infoList'];
  if (variants is List) {
    for (final variant in variants) {
      final url = _imageUrl(_map(variant)['url']);
      if (url != null) return url;
    }
  }
  return null;
}

String? _imageUrl(Object? value) {
  final url = _text(value);
  final uri = Uri.tryParse(url.startsWith('//') ? 'https:$url' : url);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
  if (uri.scheme == 'https') return uri.toString();
  if (uri.scheme == 'http' && uri.host.endsWith('.xhscdn.com')) {
    return uri.replace(scheme: 'https').toString();
  }
  return null;
}

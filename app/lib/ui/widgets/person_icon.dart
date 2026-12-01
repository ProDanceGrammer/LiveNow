import 'package:flutter/material.dart';

import '../account_icon_codec.dart';

/// Prefix of a stored picture (`people.icon` = `png:<base64>`).
const kPersonPicturePrefix = 'png:';

/// The stored text of a picture icon.
String personPictureIcon(String base64Png) => '$kPersonPicturePrefix$base64Png';

/// A person's icon: their picture, their emoji, or (neither) the initials.
class PersonIcon extends StatelessWidget {
  const PersonIcon({super.key, required this.name, this.icon, this.size = 28});

  final String name;

  /// `people.icon`: `png:<base64>`, an emoji, or null.
  final String? icon;
  final double size;

  static String initialsOf(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    String first(String s) => String.fromCharCode(s.runes.first).toUpperCase();
    if (parts.length == 1) return first(parts.first);
    return first(parts.first) + first(parts[1]);
  }

  @override
  Widget build(BuildContext context) {
    final raw = icon;
    if (raw != null && raw.startsWith(kPersonPicturePrefix)) {
      final bytes = decodeAccountIcon(raw.substring(kPersonPicturePrefix.length));
      if (bytes != null) {
        return SizedBox.square(
          dimension: size,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(size / 2),
            child: Image.memory(
              bytes,
              width: size,
              height: size,
              fit: BoxFit.cover,
              cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                  .ceil(),
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _initials(context),
            ),
          ),
        );
      }
    } else if (raw != null && raw.trim().isNotEmpty) {
      return SizedBox.square(
        dimension: size,
        child: Center(
          child: Text(
            raw.trim(),
            style: TextStyle(fontSize: size * 0.72, height: 1),
          ),
        ),
      );
    }
    return _initials(context);
  }

  Widget _initials(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: scheme.primaryContainer,
      ),
      child: Text(
        initialsOf(name),
        style: TextStyle(
          fontSize: size * 0.4,
          fontWeight: FontWeight.w600,
          color: scheme.onPrimaryContainer,
        ),
      ),
    );
  }
}

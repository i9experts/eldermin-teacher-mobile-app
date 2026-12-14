/// "Grade " in front of a class value, unless the value already says it.
///
/// Schools store the grade both ways ("5" and "Grade 5"), so a blind `'Grade $x'` showed "Grade Grade 5 - A".
/// Trims first; an empty value stays empty (no dangling "Grade ").
String withGradePrefix(String? value) {
  final v = (value ?? '').trim();
  if (v.isEmpty) return '';
  return RegExp(r'^grade\b', caseSensitive: false).hasMatch(v) ? v : 'Grade $v';
}

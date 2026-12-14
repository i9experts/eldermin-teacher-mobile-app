/// "Grade " in front of a numeric class value, unless the value already says it.
///
/// Schools store the grade both ways ("5" and "Grade 5"), so a blind `'Grade $x'` showed "Grade Grade 5 - A". Only a value that starts with a
/// digit gets the prefix: Early Years classes ("Nursery", "KG - A", "Playgroup", "Prep") and anything already worded stay as they are.
/// Trims first; an empty value stays empty (no dangling "Grade ").
String withGradePrefix(String? value) {
  final v = (value ?? '').trim();
  if (v.isEmpty) return '';
  return RegExp(r'^\d').hasMatch(v) ? 'Grade $v' : v;
}

import '../models/classroom/student_models.dart';
import '../models/teacher_profile.dart';
import 'class_match.dart';
import 'package:eldermin_teacher_app/core/utils/grade_label.dart';

/// One class (grade + optional section) this teacher is responsible for.
///
/// Sources, all from `GET /staff-portal/me` (never the JWT):
///  * `teacherProfile.classTeacherAssignments[].gradeName/sectionName` (class teacher, one per section)
///  * `teacherProfile.currentAssignments[].gradeLevel/sectionName` (subject classes)
class ClassRef {
  final String grade;
  /// '' = whole grade (assignment without a section: backend scope.util.ts:175
  /// treats an absent section as "no section restriction").
  final String section;
  final bool isClassTeacherClass;
  final List<String> subjects;

  const ClassRef({required this.grade, this.section = '', this.isClassTeacherClass = false, this.subjects = const []});

  /// Normalised identity: 'Grade 5' + 'A' == '5' + 'a'.
  String get key => '${normalizeGradeName(grade)}|${normalizeSectionName(section)}';

  String get label => section.isEmpty ? withGradePrefix(grade) : '${withGradePrefix(grade)} - $section';

  /// Does [s] belong to this class under the backend's tolerant matching? By default a student WITHOUT a section is NOT in a class that
  /// has one (attendance, marks and homework rosters stay exact). With [includeUnsectioned] (Behaviour, Students list, Student 360) a
  /// student without a section matches by class only, via the shared [sectionCovered] rule.
  bool contains(StudentSummary s, {bool includeUnsectioned = false}) =>
      sameGrade(s.grade, grade) && (includeUnsectioned ? sectionCovered(section, s.section) : (section.isEmpty || sameSection(s.section, section)));

  /// Same rule for any item that carries its own grade/section strings (a behaviour record).
  bool coversGradeSection(Object? itemGrade, Object? itemSection) => sameGrade(itemGrade, grade) && sectionCovered(section, itemSection);

  ClassRef _withSubject(String? subject, {bool classTeacher = false}) => ClassRef(
        grade: grade,
        section: section,
        isClassTeacherClass: isClassTeacherClass || classTeacher,
        subjects: subject == null || subject.isEmpty || subjects.contains(subject) ? subjects : [...subjects, subject],
      );
}

/// EVERY class this teacher is class teacher of (one per `classTeacherAssignments` entry, in the server's order, deduplicated by
/// normalised grade+section). Empty unless `isClassTeacher`. An assignment without a section is a whole-grade class (section '').
List<ClassRef> classTeacherClasses(TeacherProfile? profile) {
  if (profile == null || !profile.isClassTeacher) return const [];
  final out = <String, ClassRef>{};
  for (final ct in profile.classTeacherAssignments) {
    final g = (ct.gradeName ?? '').trim();
    if (g.isEmpty) continue;
    final c = ClassRef(grade: g, section: (ct.sectionName ?? '').trim(), isClassTeacherClass: true);
    out.putIfAbsent(c.key, () => c);
  }
  return out.values.toList();
}

/// The teacher's classes: the class-teacher classes first, then every distinct
/// assignment (deduplicated by normalised grade+section, subjects merged).
/// Assignments without a grade are ignored. Empty when the teacher has no
/// class at all (the Students screen then says so instead of listing anyone).
List<ClassRef> teacherClassesOf(TeacherProfile? profile) {
  if (profile == null) return const [];
  final byKey = <String, ClassRef>{};
  for (final c in classTeacherClasses(profile)) {
    byKey[c.key] = c;
  }
  for (final a in profile.currentAssignments) {
    final g = (a.gradeLevel ?? '').trim();
    if (g.isEmpty) continue;
    final c = ClassRef(grade: g, section: (a.sectionName ?? '').trim());
    final existing = byKey[c.key];
    byKey[c.key] = existing == null ? c._withSubject(a.subjectName) : existing._withSubject(a.subjectName);
  }
  return byKey.values.toList();
}

/// Keeps only students of [cls] (tolerant match) and, by default, only active ones.
/// Sorted by roll number then name. Defence in depth: the server returns every
/// campus student for a grade filter, never trust it to be class-scoped.
List<StudentSummary> scopeRoster(Iterable<StudentSummary> all, ClassRef cls, {bool activeOnly = true, bool includeUnsectioned = false}) {
  final seen = <String>{};
  final out = [
    for (final s in all)
      if (s.id.isNotEmpty && cls.contains(s, includeUnsectioned: includeUnsectioned) && (!activeOnly || s.isActive) && seen.add(s.id)) s
  ]..sort(StudentSummary.compareByRoll);
  return out;
}

/// Is this student in ANY of [classes]? (Used to refuse opening a Student 360
/// for someone outside the teacher's classes.)
bool inAnyClass(StudentSummary s, Iterable<ClassRef> classes, {bool includeUnsectioned = false}) =>
    classes.any((c) => c.contains(s, includeUnsectioned: includeUnsectioned));

/// The raw grade/section strings stored on students that normalise to [cls]:
/// what to put in the `grade=`/`section=` filters, because the server matches
/// them EXACTLY (`$in`, students.service.ts:520-521). Falls back to the class's
/// own strings when the list is unavailable or nothing matches.
({List<String> grades, List<String> sections}) queryVariants(ClassRef cls, GradesSections? known) {
  List<String> pick(List<String> raw, bool Function(String) match, String own) {
    final hits = {if (own.isNotEmpty) own, ...raw.where(match)};
    return hits.toList();
  }

  final grades = pick(known?.grades ?? const [], (g) => sameGrade(g, cls.grade), cls.grade);
  final sections = cls.section.isEmpty
      ? <String>[]
      : pick(known?.sections ?? const [], (s) => sameSection(s, cls.section), cls.section);
  return (grades: grades, sections: sections);
}

/// The academic year to stamp on attendance records: the most common
/// `currentAcademicYear` of the roster (student.schema.ts:141). Null when no
/// student has one - then no header is sent and the server falls back to its
/// hard-coded default ('2025-26', students.controller.ts:31).
String? academicYearOf(Iterable<StudentSummary> roster) {
  final counts = <String, int>{};
  for (final s in roster) {
    final y = s.academicYear;
    if (y != null && y.isNotEmpty) counts[y] = (counts[y] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  return (counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
}

import 'package:eldermin_teacher_app/core/models/academic/syllabus_models.dart';
import 'package:eldermin_teacher_app/core/utils/grade_label.dart';
import 'package:eldermin_teacher_app/core/utils/roster_scope.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('withGradePrefix', () {
    test('adds "Grade " when the value does not have it', () {
      expect(withGradePrefix('5'), 'Grade 5');
      expect(withGradePrefix('5 - A'), 'Grade 5 - A');
    });
    test('does not double it, whatever the case', () {
      expect(withGradePrefix('Grade 5'), 'Grade 5');
      expect(withGradePrefix('grade 5'), 'grade 5');
      expect(withGradePrefix('GRADE 5'), 'GRADE 5');
    });
    test('trims, and empty stays empty', () {
      expect(withGradePrefix('  5  '), 'Grade 5');
      expect(withGradePrefix('  Grade 5 - A  '), 'Grade 5 - A');
      expect(withGradePrefix(''), '');
      expect(withGradePrefix('   '), '');
      expect(withGradePrefix(null), '');
    });
    test('a word that merely starts with "grade" still gets the prefix', () {
      expect(withGradePrefix('Gradient 3'), 'Grade Gradient 3');
    });
  });

  group('class labels use it', () {
    Syllabus s(String grade, String section) =>
        Syllabus.fromJson({'_id': 'x', 'subjectName': 'Math', 'gradeLevel': grade, 'sectionName': section});
    test('both stored formats read the same on a syllabus (confirm sheets, list)', () {
      expect(s('5', 'A').classLabel, 'Grade 5 - A');
      expect(s('Grade 5', 'A').classLabel, 'Grade 5 - A');
      expect(s('5', '').classLabel, 'Grade 5');
      expect(s('5', 'A').title, 'Math · Grade 5 - A');
    });
    test('class picker labels', () {
      expect(const ClassRef(grade: '5', section: 'A').label, 'Grade 5 - A');
      expect(const ClassRef(grade: 'Grade 5', section: 'A').label, 'Grade 5 - A');
    });
  });
}

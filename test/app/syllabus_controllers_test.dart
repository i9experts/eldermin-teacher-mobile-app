// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'package:eldermin_teacher_app/app/common/action_failure.dart';
import 'package:eldermin_teacher_app/app/modules/home/models/section_state.dart';
import 'package:eldermin_teacher_app/app/modules/syllabus/controllers/syllabus_controller.dart';
import 'package:eldermin_teacher_app/app/modules/syllabus/controllers/syllabus_detail_controller.dart';
import 'package:eldermin_teacher_app/app/modules/syllabus/controllers/weekly_planner_controller.dart';
import 'package:eldermin_teacher_app/core/models/academic/syllabus_models.dart';
import 'package:eldermin_teacher_app/core/network/api_exception.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import '../support/auth_harness.dart';
import '../support/fake_academic_repositories.dart';

const cls5a = {'gradeLevel': 'Grade 5', 'sectionName': 'A', 'subjectName': 'Mathematics'};
const cls6b = {'gradeLevel': 'Grade 6', 'sectionName': 'B', 'subjectName': 'Science'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeSyllabusRepository repo;

  setUp(() {
    Get.reset();
    Get.testMode = true;
    repo = FakeSyllabusRepository();
  });
  tearDown(Get.reset);

  Future<({SyllabusController list, dynamic h})> makeList({List<String>? permissions, List<Map<String, Object?>> assignments = const [cls5a, cls6b], String role = 'teacher'}) async {
    final h = await signedIn(permissions: permissions, role: role);
    h.api.assignments = assignments;
    await h.auth.refreshProfile(force: true);
    return (list: SyllabusController(repository: repo, auth: h.auth, permissions: h.perms), h: h);
  }

  String idOf(SyllabusController c, String subject, String grade) => c.items.firstWhere((s) => s.subjectName == subject && s.gradeLevel == grade).id;

  group('SyllabusController: which syllabi are mine (the server scopes a teacher)', () {
    test('a teacher asks ONCE, with no filters: no teacherId / gradeLevel fan-out any more', () async {
      final c = (await makeList()).list;
      await c.load();
      expect(repo.queries, [<String, String>{}]);
    });

    test('a teacher sees EVERY syllabus the server returned (drafts, approved, archived, other sections), sorted', () async {
      repo.onList = (q) async => [
            ...allSyllabi().where((s) => s.teacherId == myStaff6 || s.teacherId == myProfile6),
            Syllabus.fromJson({'_id': 'arch', 'subjectName': 'Urdu', 'gradeLevel': 'Grade 4', 'sectionName': 'D', 'status': 'archived', 'teacherId': myStaff6}),
          ];
      final c = (await makeList()).list;
      await c.load();
      final names = c.items.map((s) => '${s.subjectName} ${s.classLabel} ${s.status}').toList();
      expect(names, hasLength(6));
      expect(names, containsAll(['Mathematics Grade 5 - A active', 'Science Grade 6 - B approved', 'Art Grade 6 - B draft', 'Mathematics Grade 7 - C active', 'Urdu Grade 4 - D archived']));
      expect(c.items.first.gradeLevel, 'Grade 4'); // sorted by grade then subject
      expect(c.items.any((s) => s.gradeLevel == 'Grade 7'), isTrue); // keyed by my teacher-profile id: still listed
    });

    test('a teacher with NO assignments still lists what the server returns (no class filter)', () async {
      final c = (await makeList(assignments: const [])).list;
      await c.load();
      expect(c.state.value.status, SectionStatus.data);
      expect(c.items, hasLength(5));
    });

    test('a failing list is an error with retry; 403 keeps the server reason; no permission asks nothing', () async {
      repo.onList = (q) async => throw ApiException('boom', statusCode: 500);
      final c = (await makeList()).list;
      await c.load();
      expect(c.state.value.status, SectionStatus.error);
      repo.onList = (q) async => throw ApiException('No staff profile is linked to this account.', statusCode: 403);
      await c.load(force: true);
      expect(c.state.value.status, SectionStatus.forbidden);
      expect(c.state.value.forbiddenDetail, 'No staff profile is linked to this account.');
      repo.onList = (q) async => throw ApiException('Forbidden resource', statusCode: 403);
      await c.load(force: true);
      expect(c.state.value.forbiddenDetail, isNull); // Nest's stock text is never shown
      final queriesBefore = repo.queries.length;
      Get.reset();
      Get.testMode = true;
      final r = await makeList(permissions: ['dashboard:view']);
      await r.list.load();
      expect(r.list.state.value.status, SectionStatus.forbidden);
      expect(repo.queries.length, queriesBefore);
    });

    test('nothing returned: honest empty state', () async {
      repo.onList = (q) async => [];
      final c = (await makeList(assignments: const [])).list;
      await c.load();
      expect(c.state.value.status, SectionStatus.empty);
    });

    test('filters: behind / completed / not published with counts', () async {
      final c = (await makeList()).list;
      await c.load();
      expect(c.countFor(SyllabusFilter.all), 5);
      expect(c.countFor(SyllabusFilter.behind), 1);
      c.setFilter(SyllabusFilter.behind);
      expect(c.filtered.single.subjectName, 'Science');
      c.setFilter(SyllabusFilter.completed);
      expect(c.filtered, isEmpty);
      expect(c.state.value.status, SectionStatus.data);
      expect(c.countFor(SyllabusFilter.notPublished), 5);
      c.setFilter(SyllabusFilter.notPublished);
      expect(c.filtered, hasLength(5));
      final id = c.items.first.id;
      await c.setPublished(id, true);
      expect(c.countFor(SyllabusFilter.notPublished), 4);
      expect(c.filtered.any((s) => s.id == id), isFalse);
    });
  });

  group('Marking coverage: optimistic with rollback', () {
    Future<(SyllabusController, String)> ready() async {
      final c = (await makeList()).list;
      await c.load();
      return (c, idOf(c, 'Mathematics', 'Grade 5').isEmpty ? '' : c.items.firstWhere((s) => s.subjectName == 'Mathematics' && s.sectionName == 'A').id);
    }

    test('the tick flips BEFORE the server answers and the totals follow; success applies the server copy', () async {
      final slow = Completer<Syllabus>();
      repo.onMark = (id, u, t, s, covered) => slow.future;
      final (c, id) = await ready();
      final before = c.byId(id)!.progress.covered;
      final f = c.markSubTopic(id, 1, 1, 3, true);
      expect(c.byId(id)!.topicAt(1, 1)!.subTopics.last.isCovered, isTrue); // optimistic
      expect(c.byId(id)!.topicAt(1, 1)!.covered, isTrue); // derived parent
      expect(c.byId(id)!.progress.covered, before + 1);
      expect(c.isPending(id, 1, 1, 3), isTrue);
      slow.complete(c.byId(id)!.withSubTopicCovered(1, 1, 3, true));
      expect(await f, isA<MarkOk>());
      expect(c.isPending(id, 1, 1, 3), isFalse);
      expect(c.byId(id)!.progress.covered, before + 1);
    });

    test('failure rolls back ONLY that item and says why (403, 404, offline)', () async {
      final (c, id) = await ready();
      final before = c.byId(id)!.progress.covered;
      for (final e in [
        ApiException('Forbidden resource', statusCode: 403),
        ApiException('Topic 9 not found in unit 1', statusCode: 404),
        ApiException('No internet connection.'),
      ]) {
        repo.onMark = (i, u, t, s, covered) async => throw e;
        final r = await c.markSubTopic(id, 1, 1, 3, true);
        expect(r, isA<MarkFailed>());
        expect(c.byId(id)!.topicAt(1, 1)!.subTopics.last.isCovered, isFalse);
        expect(c.byId(id)!.progress.covered, before);
        expect(c.isPending(id, 1, 1, 3), isFalse);
        if (e.statusCode == 403) expect((r as MarkFailed).failure.message, contains("can't update this syllabus"));
        if (e.statusCode == null) expect((r as MarkFailed).failure.message, contains('put back'));
      }
    });

    test('sends exactly the unit/topic/sub-topic numbers, the value and MY name as coveredBy', () async {
      final (c, id) = await ready();
      await c.markSubTopic(id, 1, 1, 3, true);
      await c.markTopic(id, 2, 2, true);
      expect(repo.marks[0], (id: id, u: 1, t: 1, s: 3, covered: true, by: 'Tess Teacher', notes: null, lessons: null));
      expect(repo.marks[1], (id: id, u: 2, t: 2, s: null, covered: true, by: 'Tess Teacher', notes: null, lessons: null));
    });

    test('a topic that has sub-topics is never marked directly; marking the current value is a no-op', () async {
      final (c, id) = await ready();
      expect(await c.markTopic(id, 1, 1, true), isA<MarkIgnored>());
      expect(await c.markSubTopic(id, 1, 1, 1, true), isA<MarkIgnored>()); // already covered
      expect(repo.marks, isEmpty);
    });

    test('a tap on an item with a request in flight is ignored (no double request)', () async {
      final slow = Completer<Syllabus>();
      repo.onMark = (id, u, t, s, covered) => slow.future;
      final (c, id) = await ready();
      final f = c.markSubTopic(id, 1, 1, 3, true);
      expect(await c.markSubTopic(id, 1, 1, 3, false), isA<MarkIgnored>());
      slow.complete(c.byId(id)!);
      await f;
      expect(repo.marks, hasLength(1));
    });

    test('two ticks in flight: one failing does not undo the other, one succeeding does not undo the pending one', () async {
      final a = Completer<Syllabus>(), b = Completer<Syllabus>();
      repo.onMark = (id, u, t, s, covered) => s == 3 ? a.future : b.future;
      final (c, id) = await ready();
      final base = c.byId(id)!;
      final f1 = c.markSubTopic(id, 1, 1, 3, true); // mixed numbers
      final f2 = c.markSubTopic(id, 1, 2, 1, true); // place value
      // server answers #2 first with its own copy (which does not yet include #1)
      b.complete(base.withSubTopicCovered(1, 2, 1, true));
      await f2;
      expect(c.byId(id)!.topicAt(1, 1)!.subTopics.last.isCovered, isTrue); // #1 still shown (pending, re-applied)
      expect(c.byId(id)!.topicAt(1, 2)!.subTopics.first.isCovered, isTrue);
      a.completeError(ApiException('boom', statusCode: 500));
      expect(await f1, isA<MarkFailed>());
      expect(c.byId(id)!.topicAt(1, 1)!.subTopics.last.isCovered, isFalse); // #1 rolled back
      expect(c.byId(id)!.topicAt(1, 2)!.subTopics.first.isCovered, isTrue); // #2 kept
    });

    test('unticking works the same way and re-rolls the parent', () async {
      final (c, id) = await ready();
      expect(await c.markSubTopic(id, 1, 1, 1, false), isA<MarkOk>());
      expect(c.byId(id)!.topicAt(1, 1)!.subTopics.first.isCovered, isFalse);
      expect(repo.marks.single.covered, isFalse);
    });

    test('a plain topic: tick and rollback', () async {
      final (c, id) = await ready();
      await c.markTopic(id, 2, 2, true);
      expect(c.byId(id)!.topicAt(2, 2)!.isCovered, isTrue);
      repo.onMark = (i, u, t, s, covered) async => throw ApiException('x', statusCode: 500);
      await c.markTopic(id, 2, 2, false);
      expect(c.byId(id)!.topicAt(2, 2)!.isCovered, isTrue); // rolled back to covered
    });

    test('progress after each mark matches the server rollup (9 items, percent rounded)', () async {
      final (c, id) = await ready();
      expect(c.byId(id)!.progress.percent, 33);
      await c.markSubTopic(id, 1, 1, 3, true);
      expect(c.byId(id)!.progress.percent, 44); // 4/9
      await c.markTopic(id, 2, 2, true);
      expect(c.byId(id)!.progress.percent, 56); // 5/9
    });
  });

  group('Publish to parents', () {
    Future<(SyllabusController, String)> ready({List<String>? permissions}) async {
      final c = (await makeList(permissions: permissions)).list;
      await c.load();
      return (c, c.items.firstWhere((s) => s.subjectName == 'Mathematics' && s.sectionName == 'A').id);
    }

    test('publish: PATCH once, progress while it runs, the server\'s document replaces ours', () async {
      final gate = Completer<void>();
      repo.writeGate = gate.future;
      final (c, id) = await ready();
      expect(c.byId(id)!.published, isFalse);
      final f = c.setPublished(id, true);
      await Future<void>.delayed(Duration.zero);
      expect(c.isBusy('publish:$id'), isTrue); // progress is shown
      expect(c.byId(id)!.published, isFalse); // NOT optimistic
      gate.complete();
      final r = await f;
      expect(r.ok, isTrue);
      expect(repo.publishCalls.single, (id: id, published: true));
      expect(c.byId(id)!.published, isTrue);
      expect(c.isBusy('publish:$id'), isFalse);
    });

    test('unpublish then publish again are two requests; the second never blocks on the first', () async {
      final (c, id) = await ready();
      await c.setPublished(id, true);
      expect((await c.setPublished(id, false)).ok, isTrue);
      expect(c.byId(id)!.published, isFalse);
      await c.setPublished(id, true);
      expect(repo.publishCalls.map((e) => e.published), [true, false, true]);
    });

    test('403 "You can only modify your own syllabus": the server message is shown, nothing changes, busy is released', () async {
      final (c, id) = await ready();
      repo.writeError = ApiException('You can only modify your own syllabus', statusCode: 403);
      final r = await c.setPublished(id, true);
      expect(r.ok, isFalse);
      expect(r.failure!.kind, ActionFailureKind.forbidden);
      expect(r.failure!.message, "You can't publish this syllabus. You can only modify your own syllabus");
      expect(c.byId(id)!.published, isFalse);
      expect(c.isBusy('publish:$id'), isFalse);
      // Nest's stock text is never echoed
      repo.writeError = ApiException('Forbidden resource', statusCode: 403);
      expect((await c.setPublished(id, false)).failure!.message, "You can't unpublish this syllabus.");
    });

    test('400 shows the readable server message; offline and 500 say nothing was changed', () async {
      final (c, id) = await ready();
      repo.writeError = ApiException('Could not save: Syllabus validation failed', statusCode: 400);
      var r = await c.setPublished(id, true);
      expect(r.failure!.kind, ActionFailureKind.validation);
      expect(r.failure!.message, 'Could not save: Syllabus validation failed');
      repo.writeError = ApiException('No internet connection.');
      r = await c.setPublished(id, true);
      expect(r.failure!.kind, ActionFailureKind.offline);
      expect(r.failure!.message, contains('Nothing was changed'));
      repo.writeError = ApiException('x', statusCode: 500);
      r = await c.setPublished(id, true);
      expect(r.failure!.kind, ActionFailureKind.server);
      expect(c.byId(id)!.published, isFalse);
    });

    test('a second publish while one is in flight is refused locally (no second request)', () async {
      final gate = Completer<void>();
      repo.writeGate = gate.future;
      final (c, id) = await ready();
      final f = c.setPublished(id, true);
      await Future<void>.delayed(Duration.zero);
      expect((await c.setPublished(id, true)).ok, isFalse);
      gate.complete();
      await f;
      expect(repo.publishCalls, hasLength(1));
    });

    test('behind-schedule: set, clear, and the server message on refusal', () async {
      final (c, id) = await ready();
      expect((await c.setBehind(id, true)).ok, isTrue);
      expect(c.byId(id)!.isBehind, isTrue);
      expect(c.countFor(SyllabusFilter.behind), 2);
      await c.setBehind(id, false);
      expect(c.byId(id)!.isBehind, isFalse);
      repo.writeError = ApiException('You can only modify your own syllabus', statusCode: 403);
      expect((await c.setBehind(id, true)).failure!.message, contains('You can only modify your own syllabus'));
    });
  });

  group('Marking with notes, and lessons', () {
    Future<(SyllabusController, String)> ready({List<String>? permissions}) async {
      final c = (await makeList(permissions: permissions)).list;
      await c.load();
      return (c, c.items.firstWhere((s) => s.subjectName == 'Mathematics' && s.sectionName == 'A').id);
    }

    test('a plain topic tick sends no notes', () async {
      final (c, id) = await ready();
      await c.markTopic(id, 2, 2, true);
      expect(repo.marks.last.notes, isNull);
      expect(repo.marks.last.lessons, isNull);
    });

    test('a tick with notes / lessons used sends them; an unknown topic is ignored locally', () async {
      final (c, id) = await ready();
      expect(await c.markTopic(id, 9, 1, true, notes: 'x'), isA<MarkIgnored>());
      expect(repo.marks, isEmpty);
      expect(await c.markTopic(id, 2, 2, true, notes: 'Done on the board', lessonsUsed: 2), isA<MarkOk>());
      expect(repo.marks.single, (id: id, u: 2, t: 2, s: null, covered: true, by: 'Tess Teacher', notes: 'Done on the board', lessons: 2));
    });

    test('saveTopicNote re-sends isCovered:true with the note and replaces the document; failures keep the topic covered', () async {
      final (c, id) = await ready();
      await c.markTopic(id, 2, 2, true);
      final r = await c.saveTopicNote(id, 2, 2, notes: 'Revise', lessonsUsed: 3);
      expect(r.ok, isTrue);
      expect(repo.marks.last, (id: id, u: 2, t: 2, s: null, covered: true, by: 'Tess Teacher', notes: 'Revise', lessons: 3));
      repo.onMark = (i, u, t, s, cov) async => throw ApiException('Could not save: notes is invalid', statusCode: 400);
      final bad = await c.saveTopicNote(id, 2, 2, notes: 'x');
      expect(bad.failure!.message, 'Could not save: notes is invalid');
      expect(c.byId(id)!.topicAt(2, 2)!.isCovered, isTrue);
    });

    test('a sub-topic marking is never sent with notes (MarkSubTopicDto notes are not offered)', () async {
      final (c, id) = await ready();
      await c.markSubTopic(id, 1, 1, 3, true);
      expect(repo.marks.single.notes, isNull);
    });

    test('add, edit, delete a lesson: each is one request and the returned document replaces ours', () async {
      final (c, id) = await ready();
      final before = c.byId(id)!.topicAt(1, 1)!.lessons.length;
      expect((await c.addLesson(id, 1, 1, const LessonDraft(title: 'Song', type: 'video', url: 'https://e.test/s'))).ok, isTrue);
      expect(c.byId(id)!.topicAt(1, 1)!.lessons, hasLength(before + 1));
      final added = c.byId(id)!.topicAt(1, 1)!.lessons.last;
      expect(added.no, greaterThan(0));
      expect((await c.updateLesson(id, 1, 1, added.no, const LessonDraft(title: 'Song v2', type: 'reading', url: 'https://e.test/s2'))).ok, isTrue);
      expect(c.byId(id)!.topicAt(1, 1)!.lessons.last.title, 'Song v2');
      expect((await c.deleteLesson(id, 1, 1, added.no)).ok, isTrue);
      expect(c.byId(id)!.topicAt(1, 1)!.lessons, hasLength(before));
      expect(repo.lessonCalls, ['add', 'update', 'delete']);
    });

    test('lesson 400 / 403 / 404: the server message is shown and the lessons are unchanged', () async {
      final (c, id) = await ready();
      final before = c.byId(id)!.topicAt(1, 1)!.lessons.length;
      for (final (code, msg) in [(400, 'A lesson needs a link (video, document, or reading).'), (403, 'You can only modify your own syllabus'), (404, 'Lesson 9 not found in topic 1')]) {
        repo.writeError = ApiException(msg, statusCode: code);
        final r = await c.addLesson(id, 1, 1, const LessonDraft(title: 'x', type: 'video', url: 'https://e.test'));
        expect(r.failure!.message, contains(msg), reason: '$code');
      }
      expect(c.byId(id)!.topicAt(1, 1)!.lessons, hasLength(before));
      expect(c.isBusy('lesson:$id'), isFalse);
    });
  });

  group('Permission gating: a view-only role never writes', () {
    const viewOnly = ['teaching:view', 'teaching:syllabus:view'];
    const writer = ['teaching:view', 'teaching:syllabus:view', 'teaching:syllabus:manage'];

    test('canWrite follows teaching:syllabus:manage for a custom role; the built-in teacher can always write', () async {
      expect((await makeList(permissions: viewOnly)).list.canWrite, isFalse);
      expect((await makeList(permissions: writer)).list.canWrite, isTrue);
      expect((await makeList()).list.canWrite, isTrue);
    });

    test('a view-only role: marks, publish, behind, notes and lessons are refused locally with NO request', () async {
      final c = (await makeList(permissions: viewOnly)).list;
      await c.load();
      final id = c.items.first.id;
      final topicId = c.items.firstWhere((s) => s.topicAt(2, 2) != null).id;
      expect(c.canView, isTrue);
      expect(await c.markSubTopic(id, 1, 1, 3, true), isA<MarkFailed>());
      expect(await c.markTopic(topicId, 2, 2, true), isA<MarkFailed>());
      for (final r in [
        await c.setPublished(id, true),
        await c.setBehind(id, true),
        await c.saveTopicNote(topicId, 2, 2, notes: 'x'),
        await c.addLesson(id, 1, 1, const LessonDraft(title: 'x', type: 'link', url: 'https://e.test')),
        await c.updateLesson(id, 1, 1, 1, const LessonDraft(title: 'x', type: 'link', url: 'https://e.test')),
        await c.deleteLesson(id, 1, 1, 1),
      ]) {
        expect(r.ok, isFalse);
        expect(r.failure!.kind, ActionFailureKind.forbidden);
      }
      expect(repo.marks, isEmpty);
      expect(repo.publishCalls, isEmpty);
      expect(repo.behindCalls, isEmpty);
      expect(repo.lessonCalls, isEmpty);
      expect(c.byId(id)!.published, isFalse);
    });
  });

  group('SyllabusDetailController', () {
    test('shows a syllabus from the list without asking the server again', () async {
      final h = await makeList();
      await h.list.load();
      final id = h.list.items.first.id;
      final d = SyllabusDetailController(id: id, list: h.list, repository: repo);
      repo.onOne = (_) async => throw StateError('must not fetch');
      await d.load();
      expect(d.state.value.status, SectionStatus.data);
    });

    test('a cold link to one of mine that the list missed is fetched and added', () async {
      final h = await makeList();
      repo.onList = (q) async => [];
      final target = allSyllabi().firstWhere((s) => s.subjectName == 'Mathematics' && s.sectionName == 'A');
      repo.onOne = (id) async => target;
      final d = SyllabusDetailController(id: target.id, list: h.list, repository: repo);
      await d.load();
      expect(d.state.value.status, SectionStatus.data);
      expect(h.list.byId(target.id), isNotNull);
    });

    test('404 and 403 on the cold fetch; the server\'s "You can only view your own syllabus" is kept', () async {
      final h = await makeList();
      repo.onList = (q) async => [];
      final d = SyllabusDetailController(id: 'zz', list: h.list, repository: repo);
      await d.load();
      expect(d.state.value.status, SectionStatus.unavailable);
      repo.onOne = (id) async => throw ApiException('You can only view your own syllabus', statusCode: 403);
      await d.load();
      expect(d.state.value.status, SectionStatus.forbidden);
      expect(d.state.value.forbiddenDetail, 'You can only view your own syllabus');
    });

    test('lessons: only http(s) links are opened', () async {
      final opened = <Uri>[];
      final h = await makeList();
      final d = SyllabusDetailController(id: 'x', list: h.list, repository: repo, opener: (u) async {
        opened.add(u);
        return true;
      });
      expect(await d.openLesson(const SyllabusLesson(no: 1, url: 'https://example.test/v')), isTrue);
      expect(await d.openLesson(const SyllabusLesson(no: 2, url: 'javascript:alert(1)')), isFalse);
      expect(await d.openLesson(const SyllabusLesson(no: 3)), isFalse);
      expect(await d.openLesson(const SyllabusLesson(no: 4, fileUrl: 'file:///etc/passwd')), isFalse);
      expect(opened.map((u) => u.toString()), ['https://example.test/v']);
    });

    test('topic expansion toggles', () async {
      final h = await makeList();
      final d = SyllabusDetailController(id: 'x', list: h.list, repository: repo);
      d.toggleTopic(1, 2);
      expect(d.expanded, {'1:2'});
      d.toggleTopic(1, 2);
      expect(d.expanded, isEmpty);
    });
  });

  group('WeeklyPlannerController', () {
    var now = DateTime(2026, 10, 5, 9, 0);

    Future<WeeklyPlannerController> make() async {
      final h = await makeList();
      await h.list.load();
      final c = WeeklyPlannerController(repository: repo, syllabi: h.list, auth: h.h.auth, clock: () => now);
      return c;
    }

    setUp(() => now = DateTime(2026, 10, 5, 9, 0));

    test('asks for the planner with MY ids (staff + profile) and shows the server\'s current week', () async {
      final c = await make();
      await c.load();
      expect(repo.plannerCalls.single, [myStaff6, myProfile6]);
      expect(c.state.value.status, SectionStatus.data);
      expect(c.offset.value, 0);
      expect(c.weekLabel, 'This week');
      final k = c.cards;
      expect(k.map((e) => e.week).toSet(), {5});
      final maths = k.firstWhere((e) => e.entry.subjectName == 'Mathematics');
      expect(maths.rows.map((r) => r.sub.name).toSet(), {'Mixed numbers', 'Place value'});
    });

    test('week navigation: next shows the sub-topics planned for the next week, labels and bounds', () async {
      final c = await make();
      await c.load();
      c.later();
      expect(c.weekLabel, 'Next week');
      final maths = c.cards.firstWhere((e) => e.entry.subjectName == 'Mathematics');
      expect(maths.week, 6);
      expect(maths.rows.map((r) => r.sub.name), ['Rounding']);
      expect(maths.earlier, isEmpty); // "earlier" is only shown for this week
      c.later();
      expect(c.weekLabel, 'In 2 weeks');
      c.thisWeek();
      expect(c.offset.value, 0);
      c.earlier();
      expect(c.weekLabel, 'Last week');
      expect(c.cards.firstWhere((e) => e.entry.subjectName == 'Mathematics').rows.map((r) => r.sub.name), ['Unlike denominators']);
      for (var i = 0; i < 10; i++) {
        c.earlier();
      }
      expect(c.canGoEarlier, isFalse);
      expect(c.cards.every((e) => e.week >= 1), isTrue);
      expect(c.weekLabel, '4 weeks ago');
    });

    test('later stops at the last planned week of any syllabus', () async {
      final c = await make();
      await c.load();
      for (var i = 0; i < 30; i++) {
        c.later();
      }
      expect(c.canGoLater, isFalse);
      expect(c.offset.value, lessThan(13));
    });

    test('this week also lists sub-topics planned for EARLIER weeks and still not covered (real plannedWeek data)', () async {
      final c = await make();
      await c.load();
      final science = c.cards.firstWhere((e) => e.entry.subjectName == 'Science');
      expect(science.earlier.map((r) => r.sub.name), ['Outputs']); // planned week 3, not covered
      final maths = c.cards.firstWhere((e) => e.entry.subjectName == 'Mathematics');
      expect(maths.earlier, isEmpty);
    });

    test('empty planner, error then retry, 403', () async {
      final c = await make();
      repo.onPlanner = (_) async => [];
      await c.load();
      expect(c.state.value.status, SectionStatus.empty);
      repo.onPlanner = (_) async => throw ApiException('boom', statusCode: 500);
      await c.load(force: true);
      expect(c.state.value.status, SectionStatus.error);
      repo.onPlanner = (_) async => throw ApiException('Forbidden resource', statusCode: 403);
      await c.load(force: true);
      expect(c.state.value.status, SectionStatus.forbidden);
    });

    test('a tick made in the planner updates the syllabus (optimistic) and shows in the planner row', () async {
      final c = await make();
      await c.load();
      final maths = c.cards.firstWhere((e) => e.entry.subjectName == 'Mathematics');
      final id = maths.entry.syllabusId;
      final f = c.syllabi.markSubTopic(id, 1, 1, 3, true);
      expect(c.cards.firstWhere((e) => e.entry.syllabusId == id).rows.firstWhere((r) => r.sub.name == 'Mixed numbers').sub.isCovered, isTrue);
      await f;
    });

    test('the anchor week goes stale when the CALENDAR DAY changes (injectable clock, no wall clock)', () async {
      final c = await make();
      await c.load();
      expect(c.fetchedDay, DateTime(2026, 10, 5));
      c.later();
      now = DateTime(2026, 10, 5, 23, 59);
      await c.refreshIfStale();
      expect(repo.plannerCalls, hasLength(1)); // same day: no reload, offset kept
      expect(c.offset.value, 1);
      now = DateTime(2026, 10, 6, 0, 1);
      await c.refreshIfStale();
      expect(repo.plannerCalls, hasLength(2));
      expect(c.offset.value, 0); // re-anchored to "this week"
      expect(c.fetchedDay, DateTime(2026, 10, 6));
    });

    test('without teaching:view nothing is requested', () async {
      final h = await makeList(permissions: ['dashboard:view']);
      final c = WeeklyPlannerController(repository: repo, syllabi: h.list, auth: h.h.auth, clock: () => now);
      await c.load();
      expect(c.state.value.status, SectionStatus.forbidden);
      expect(repo.plannerCalls, isEmpty);
    });
  });
}

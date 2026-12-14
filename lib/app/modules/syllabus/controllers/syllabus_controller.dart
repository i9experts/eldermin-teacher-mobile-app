import 'package:get/get.dart';
import '../../../../core/models/academic/syllabus_models.dart';
import '../../../../core/services/permission_service.dart';
import '../../../../core/services/syllabus_repository.dart';
import '../../../common/action_failure.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../home/models/section_state.dart';

enum SyllabusFilter {
  all('All'),
  behind('Behind'),
  completed('Completed'),
  notPublished('Not published');

  final String label;
  const SyllabusFilter(this.label);
}

/// Outcome of marking coverage.
sealed class MarkResult {
  const MarkResult();
}

class MarkOk extends MarkResult {
  const MarkOk();
}

class MarkFailed extends MarkResult {
  final ActionFailure failure;
  const MarkFailed(this.failure);
}

class MarkIgnored extends MarkResult {
  const MarkIgnored();
}

/// Outcome of a write that returns the saved syllabus (publish, behind-schedule, notes, lessons).
class SyllabusWrite {
  /// Null on success.
  final ActionFailure? failure;
  const SyllabusWrite.ok() : failure = null;
  const SyllabusWrite.failed(ActionFailure this.failure);
  bool get ok => failure == null;
}

class _Pending {
  final int unitNo;
  final int topicNo;
  final int? subNo;
  final bool covered;
  const _Pending(this.unitNo, this.topicNo, this.subNo, this.covered);
}

/// "My syllabi" (`/syllabus`, `/syllabus/:id`), coverage marking, publish to parents, behind-schedule and lessons.
///
/// Which syllabi are mine: the SERVER decides. For a teacher caller `GET /syllabus` returns only syllabi whose `teacherId` is the caller's
/// Staff or TeacherProfile id (resolved from the DB, syllabus.service.ts findAll; a `teacherId` query is overwritten), and `findOne` / every
/// write 403 "You can only view|modify your own syllabus" for anyone else's. Teacher is the only role the app admits ([kAllowedRoles]), so
/// the list shows EVERY syllabus the server returns: no `teacherId` / `gradeLevel` fan-out and no client-side narrowing (the old rules
/// existed because the server used to scope by campus only).
///
/// Marking is OPTIMISTIC: the tick flips at once, `PATCH mark-sub-topic` / `mark-topic` follows, the server's saved syllabus (re-rolled totals)
/// replaces ours, a failure rolls back ONLY that item. An item with a request in flight ignores further taps. A topic that has sub-topics is
/// never marked directly (the server would set it without the rollup noticing, syllabus.service.ts markTopic): its state derives from its
/// sub-topics. Publish / behind-schedule / notes / lessons are NOT optimistic: progress is shown, then the server's returned document
/// replaces ours (`busy`), and a 403 / 400 shows the server's own message.
class SyllabusController extends GetxController {
  final SyllabusRepository? _repo;
  final AuthController? _auth;
  final PermissionService? _perms;

  SyllabusController({SyllabusRepository? repository, AuthController? auth, PermissionService? permissions})
      : _repo = repository,
        _auth = auth,
        _perms = permissions;

  SyllabusRepository get repo => _repo ?? Get.find<SyllabusRepository>();
  AuthController get auth => _auth ?? Get.find<AuthController>();
  PermissionService get perms => _perms ?? Get.find<PermissionService>();

  final state = Rx<SectionState<List<Syllabus>>>(const SectionState.loading());
  final filter = SyllabusFilter.all.obs;

  /// Items with a request in flight (`s:<syllabus>:<unit>:<topic>:<sub|->`).
  final pending = <String>{}.obs;
  final _inflight = <String, _Pending>{};

  /// Non-optimistic writes in flight (`publish:<id>`, `behind:<id>`, `note:<id>:<u>:<t>`, `lesson:<id>`).
  final busy = <String>{}.obs;
  int _token = 0;

  /// My Staff id and TeacherProfile id: the weekly planner asks the server for each (`GET /syllabus/weekly-planner?teacherId=`).
  List<String> get myIds {
    final out = <String>[];
    final s = auth.staffId;
    final p = auth.teacherProfileId;
    if (s != null && s.isNotEmpty) out.add(s);
    if (p != null && p.isNotEmpty && p != s) out.add(p);
    return out;
  }

  bool get canView {
    auth.staffMe.value;
    return perms.canAccess('teaching:view', subModuleKey: 'syllabus');
  }

  /// May this user mark coverage / publish / edit lessons? Same source as every write button ([PermissionService.canManage]): a view-only
  /// custom role sees none of these actions.
  bool get canWrite {
    auth.staffMe.value;
    return perms.canManage('teaching', subModuleKey: 'syllabus');
  }

  String get myName => auth.staffMe.value?.user.name ?? '';

  List<Syllabus> get items => state.value.data ?? const [];

  bool _matches(SyllabusFilter f, Syllabus s) => switch (f) {
        SyllabusFilter.all => true,
        SyllabusFilter.behind => s.isBehind,
        SyllabusFilter.completed => s.isCompleted,
        SyllabusFilter.notPublished => !s.published,
      };

  List<Syllabus> get filtered => items.where((s) => _matches(filter.value, s)).toList();

  int countFor(SyllabusFilter f) => items.where((s) => _matches(f, s)).length;

  @override
  void onReady() {
    super.onReady();
    load();
  }

  void setFilter(SyllabusFilter f) => filter.value = f;

  Future<void> load({bool force = false}) async {
    if (!canView) {
      state.value = const SectionState.forbidden();
      return;
    }
    if (!force && state.value.hasData) return;
    final token = ++_token;
    if (!state.value.hasData) state.value = const SectionState.loading();
    try {
      final mine = [...await repo.list()];
      if (token != _token) return;
      mine.sort((a, b) {
          final g = a.gradeLevel.compareTo(b.gradeLevel);
        return g != 0 ? g : a.subjectName.compareTo(b.subjectName);
      });
      state.value = mine.isEmpty ? const SectionState.empty() : SectionState.data(mine);
    } catch (e) {
      if (token != _token) return;
      state.value = SectionState<List<Syllabus>>.fromError(e, previous: state.value);
    }
  }

  Future<void> reload() async {
    await auth.refreshProfile(force: true);
    await load(force: true);
  }

  Future<void> ensureLoaded() async {
    if (state.value.hasData || state.value.status == SectionStatus.empty) return;
    await load(force: state.value.status == SectionStatus.error);
  }

  Syllabus? byId(String id) {
    for (final s in items) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Replaces (or adds) a syllabus, keeping the sort order.
  void upsert(Syllabus s) {
    final list = [...items];
    final i = list.indexWhere((x) => x.id == s.id);
    if (i >= 0) {
      list[i] = s;
    } else {
      list.add(s);
    }
    state.value = SectionState.data(list);
  }

  // ── marking ──────────────────────────────────────────────────

  static String _key(String sid, int u, int t, int? s) => 's:$sid:$u:$t:${s ?? '-'}';

  bool isPending(String sid, int unitNo, int topicNo, [int? subNo]) => pending.contains(_key(sid, unitNo, topicNo, subNo));

  /// The server's saved syllabus, with the OTHER in-flight optimistic marks of the same syllabus re-applied on top.
  Syllabus _reapply(Syllabus server, String sid, String except) {
    var s = server;
    _inflight.forEach((k, p) {
      if (k == except || !k.startsWith('s:$sid:')) return;
      s = p.subNo == null ? s.withTopicCovered(p.unitNo, p.topicNo, p.covered) : s.withSubTopicCovered(p.unitNo, p.topicNo, p.subNo!, p.covered);
    });
    return s;
  }

  Future<MarkResult> markSubTopic(String sid, int unitNo, int topicNo, int subNo, bool covered) =>
      _mark(sid, unitNo, topicNo, subNo, covered);

  /// Only for a topic WITHOUT sub-topics. A plain tap sends no notes; [notes] / [lessonsUsed] come from the optional notes sheet.
  Future<MarkResult> markTopic(String sid, int unitNo, int topicNo, bool covered, {String? notes, int? lessonsUsed}) =>
      _mark(sid, unitNo, topicNo, null, covered, notes: notes, lessonsUsed: lessonsUsed);

  Future<MarkResult> _mark(String sid, int unitNo, int topicNo, int? subNo, bool covered, {String? notes, int? lessonsUsed}) async {
    if (!canWrite) return MarkFailed(_noWrite('update this syllabus'));
    final key = _key(sid, unitNo, topicNo, subNo);
    final before = byId(sid);
    if (before == null || pending.contains(key)) return const MarkIgnored();
    final topic = before.topicAt(unitNo, topicNo);
    if (topic == null) return const MarkIgnored();
    if (subNo == null && topic.hasSubTopics) return const MarkIgnored(); // derived from its sub-topics, never marked directly
    final already = subNo == null ? topic.isCovered : (topic.subTopics.where((s) => s.no == subNo).firstOrNull?.isCovered ?? covered);
    if (already == covered) return const MarkIgnored();
    _inflight[key] = _Pending(unitNo, topicNo, subNo, covered);
    pending.add(key);
    upsert(subNo == null ? before.withTopicCovered(unitNo, topicNo, covered) : before.withSubTopicCovered(unitNo, topicNo, subNo, covered)); // optimistic
    try {
      final saved = subNo == null
          ? await repo.markTopic(sid, unitNo: unitNo, topicNo: topicNo, covered: covered, coveredBy: myName, notes: notes, actualLessonsUsed: lessonsUsed)
          : await repo.markSubTopic(sid, unitNo: unitNo, topicNo: topicNo, subTopicNo: subNo, covered: covered, coveredBy: myName);
      _inflight.remove(key);
      upsert(_reapply(saved, sid, key));
      return const MarkOk();
    } catch (e) {
      _inflight.remove(key);
      final now = byId(sid);
      if (now != null) {
        // Roll back ONLY this item (other marks of the syllabus keep their own state).
        upsert(subNo == null ? now.withTopicCovered(unitNo, topicNo, !covered) : now.withSubTopicCovered(unitNo, topicNo, subNo, !covered));
      }
      return MarkFailed(ActionFailure.from(e, what: 'update this syllabus', keep: 'The tick was put back.'));
    } finally {
      pending.remove(key);
    }
  }

  // ── non-optimistic writes ───────────────────────────────────

  ActionFailure _noWrite(String what) => ActionFailure(ActionFailureKind.forbidden, "You can't $what: your role can view the syllabus but not change it.");

  bool isBusy(String key) => busy.contains(key);

  /// Runs [call] with [key] marked busy; the returned document replaces ours, a failure becomes the server's own message.
  Future<SyllabusWrite> _write(String key, String what, Future<Syllabus> Function() call) async {
    if (!canWrite) return SyllabusWrite.failed(_noWrite(what));
    if (busy.contains(key)) return SyllabusWrite.failed(ActionFailure(ActionFailureKind.other, 'Still working on the last change. Wait a moment.'));
    busy.add(key);
    try {
      upsert(await call());
      return const SyllabusWrite.ok();
    } catch (e) {
      return SyllabusWrite.failed(ActionFailure.from(e, what: what, keep: 'Nothing was changed.'));
    } finally {
      busy.remove(key);
    }
  }

  /// `PATCH :id/publish`. Publishing makes the syllabus (and its coverage) visible to the parents of the class.
  Future<SyllabusWrite> setPublished(String sid, bool published) =>
      _write('publish:$sid', published ? 'publish this syllabus' : 'unpublish this syllabus', () => repo.setPublished(sid, published));

  /// `PATCH :id/behind-schedule`.
  Future<SyllabusWrite> setBehind(String sid, bool behind) =>
      _write('behind:$sid', 'update this syllabus', () => repo.setBehind(sid, behind));

  /// Saves notes / lessons used on a topic WITHOUT sub-topics that is (or is being) covered (`mark-topic` with `isCovered: true`).
  Future<SyllabusWrite> saveTopicNote(String sid, int unitNo, int topicNo, {String? notes, int? lessonsUsed}) =>
      _write('note:$sid:$unitNo:$topicNo', 'save this note',
          () => repo.markTopic(sid, unitNo: unitNo, topicNo: topicNo, covered: true, coveredBy: myName, notes: notes, actualLessonsUsed: lessonsUsed));

  Future<SyllabusWrite> addLesson(String sid, int unitNo, int topicNo, LessonDraft d) =>
      _write('lesson:$sid', 'add this lesson', () => repo.addLesson(sid, unitNo: unitNo, topicNo: topicNo, draft: d));

  Future<SyllabusWrite> updateLesson(String sid, int unitNo, int topicNo, int lessonNo, LessonDraft d) =>
      _write('lesson:$sid', 'save this lesson', () => repo.updateLesson(sid, unitNo: unitNo, topicNo: topicNo, lessonNo: lessonNo, draft: d));

  Future<SyllabusWrite> deleteLesson(String sid, int unitNo, int topicNo, int lessonNo) =>
      _write('lesson:$sid', 'delete this lesson', () => repo.deleteLesson(sid, unitNo: unitNo, topicNo: topicNo, lessonNo: lessonNo));
}

import 'package:dio/dio.dart';
import '../constants/api_constants.dart';
import '../models/academic/syllabus_models.dart';
import '../models/json_helpers.dart';
import '../network/api_exception.dart';
import '../network/base_client.dart';
import '../network/response_shape.dart';
import '../network/dio_exception_handler.dart';

/// Syllabus tracking and publishing: list, one, mark topic / sub-topic, publish to parents, behind-schedule, lessons, weekly planner.
///
/// Backend (eldermin-backend/src/syllabus/, `jamibranch` = release/backend-teacher-v1 + main incl. PR #340): syllabus.controller.ts ->
/// syllabus.service.ts. TEACHER callers are scoped to THEIR OWN syllabi on the server: `findAll` filters by the caller's teacherId (Staff id
/// or TeacherProfile id, resolved from the DB, never from the request), and `findOne` / `update` / mark / publish / behind-schedule / lessons
/// 403 with "You can only view|modify your own syllabus". Writes (mark, lessons, publish) additionally need
/// `RolesOrModuleManage('academics', STAFF_WRITE_ROLES, allowModuleWide)`; `PATCH :id/behind-schedule` has NO role decorator (owner check only).
/// Every save runs with `validateModifiedOnly` (945e0e2): a Mongoose validation failure is now a readable 400 ("Could not save: ..."), not a 500.
/// NOT used on purpose (out of scope): POST / PUT / DELETE syllabus, :id/approve, enrollments, forum, SLO templates, pacing guide.
/// There is NO `GET /syllabus/:id/lessons`: lessons are nested in `units[].topics[].lessons[]` of the syllabus document.
class SyllabusRepository {
  final BaseClient _client;
  SyllabusRepository([BaseClient? client]) : _client = client ?? BaseClient();

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      throw DioExceptionHandler.handle(e);
    }
  }

  static List<Map<String, dynamic>> _rows(Object? data, String what) => expectRows(data, what: what);

  /// `GET /syllabus` (optionally narrowed by [query]: SyllabusQueryDto). For a teacher the server already returns ONLY their own syllabi
  /// (syllabus.service.ts findAll: `teacherId` in my Staff / TeacherProfile ids; a `teacherId` in the query is overwritten). Bare array of
  /// FULL documents, no pagination.
  Future<List<Syllabus>> list([Map<String, String> query = const {}]) => _guard(() async {
        final res = await _client.get(ApiConstants.syllabus, queryParameters: query);
        return _rows(res.data, 'the syllabus').map(Syllabus.fromJson).where((s) => s.id.isNotEmpty).toList();
      });

  /// `GET /syllabus/:id`. 404 when it does not exist, 403 "You can only view your own syllabus" for a teacher who does not own it.
  Future<Syllabus> one(String id) => _guard(() async {
        final res = await _client.get(ApiConstants.syllabusById(id));
        final s = Syllabus.fromJson(expectMap(res.data, what: 'this syllabus'));
        if (s.id.isEmpty) throw ApiException('Syllabus not found', statusCode: 404);
        return s;
      });

  /// `PATCH /syllabus/:id/mark-topic` { unitNo, topicNo, isCovered, coveredBy?, actualLessonsUsed?, notes? } (MarkTopicDto). Returns the whole
  /// saved syllabus with the re-rolled totals. Re-sending `isCovered: true` for an already covered topic only adds the notes (the server
  /// stamps `coveredDate` again).
  Future<Syllabus> markTopic(String id, {required int unitNo, required int topicNo, required bool covered, String? coveredBy, String? notes, int? actualLessonsUsed}) => _guard(() async {
        final res = await _client.patch(ApiConstants.syllabusMarkTopic(id), data: {
          'unitNo': unitNo,
          'topicNo': topicNo,
          'isCovered': covered,
          if (coveredBy != null && coveredBy.isNotEmpty) 'coveredBy': coveredBy,
          if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
          if (actualLessonsUsed != null) 'actualLessonsUsed': actualLessonsUsed,
        });
        return _saved(res.data);
      });

  /// `PATCH /syllabus/:id/mark-sub-topic` { unitNo, topicNo, subTopicNo, isCovered, coveredBy? } (MarkSubTopicDto, syllabus.dto.ts:102-109).
  Future<Syllabus> markSubTopic(String id, {required int unitNo, required int topicNo, required int subTopicNo, required bool covered, String? coveredBy}) => _guard(() async {
        final res = await _client.patch(ApiConstants.syllabusMarkSubTopic(id), data: {
          'unitNo': unitNo,
          'topicNo': topicNo,
          'subTopicNo': subTopicNo,
          'isCovered': covered,
          if (coveredBy != null && coveredBy.isNotEmpty) 'coveredBy': coveredBy,
        });
        return _saved(res.data);
      });

  /// `PATCH /syllabus/:id/publish` { published } (SetPublishedDto). Returns the whole syllabus with the new `publishedToStudents`. The FIRST
  /// publish (never published before) also sends the parents an in-app "syllabus" notification (best effort, server side).
  Future<Syllabus> setPublished(String id, bool published) => _guard(() async {
        final res = await _client.patch(ApiConstants.syllabusPublish(id), data: {'published': published});
        return _saved(res.data);
      });

  /// `PATCH /syllabus/:id/behind-schedule` { behind }. `behind: false` recomputes the track status from coverage.
  Future<Syllabus> setBehind(String id, bool behind) => _guard(() async {
        final res = await _client.patch(ApiConstants.syllabusBehindSchedule(id), data: {'behind': behind});
        return _saved(res.data);
      });

  /// `POST /syllabus/:id/lessons` (CreateLessonDto): { unitNo, topicNo, title, type, url?, description?, dueDate?, releaseDate? }. The server
  /// refuses a lesson without a link (400 "A lesson needs a link ..."). Returns the whole syllabus.
  Future<Syllabus> addLesson(String id, {required int unitNo, required int topicNo, required LessonDraft draft}) => _guard(() async {
        final res = await _client.post(ApiConstants.syllabusLessons(id), data: {'unitNo': unitNo, 'topicNo': topicNo, ...draft.toCreateJson()});
        return _saved(res.data);
      });

  /// `PATCH /syllabus/:id/lessons` (UpdateLessonDto): { unitNo, topicNo, lessonNo, ...changed fields }. Returns the whole syllabus.
  Future<Syllabus> updateLesson(String id, {required int unitNo, required int topicNo, required int lessonNo, required LessonDraft draft}) => _guard(() async {
        final res = await _client.patch(ApiConstants.syllabusLessons(id), data: {'unitNo': unitNo, 'topicNo': topicNo, 'lessonNo': lessonNo, ...draft.toUpdateJson()});
        return _saved(res.data);
      });

  /// `DELETE /syllabus/:id/lessons` { unitNo, topicNo, lessonNo } (DeleteLessonDto; the id is in the BODY). Returns the whole syllabus.
  Future<Syllabus> deleteLesson(String id, {required int unitNo, required int topicNo, required int lessonNo}) => _guard(() async {
        final res = await _client.delete(ApiConstants.syllabusLessons(id), data: {'unitNo': unitNo, 'topicNo': topicNo, 'lessonNo': lessonNo});
        return _saved(res.data);
      });

  Syllabus _saved(Object? data) {
    final s = Syllabus.fromJson(asJsonMap(data));
    if (s.id.isEmpty) throw ApiException('The server saved the change but sent nothing back. Pull to refresh.');
    return s;
  }

  /// `GET /syllabus/weekly-planner?teacherId=<id>` for each id (Staff id; the TeacherProfile id too, UNVERIFIED which one real data
  /// holds), merged by syllabus. Current week only, per syllabus (syllabus.service.ts:301-332).
  Future<List<PlannerEntry>> weeklyPlanner(Iterable<String> teacherIds) => _guard(() async {
        final byId = <String, PlannerEntry>{};
        for (final id in teacherIds.where((e) => e.isNotEmpty).toSet()) {
          final res = await _client.get(ApiConstants.syllabusWeeklyPlanner, queryParameters: {'teacherId': id});
          for (final e in _rows(res.data, 'the weekly planner').map(PlannerEntry.fromJson)) {
            if (e.syllabusId.isNotEmpty) byId[e.syllabusId] = e;
          }
        }
        return byId.values.toList();
      });
}

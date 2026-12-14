import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../../core/models/academic/syllabus_models.dart';
import '../../../../core/utils/classroom_format.dart';
import '../../../../core/widgets/app_widgets.dart';
import '../../../../core/widgets/screen_state_view.dart';
import '../../../routes/app_routes.dart';
import '../../home/models/section_state.dart';
import '../../homework/views/widgets/homework_widgets.dart' show InfoLine;
import '../../lesson_plans/views/widgets/lesson_plan_widgets.dart' show NoteBox;
import '../controllers/syllabus_controller.dart';
import '../controllers/syllabus_detail_controller.dart';
import 'syllabus_sheets.dart';
import 'widgets/syllabus_widgets.dart';
import '../../../../core/design/design.dart';
import '../../../utils/toast_util.dart';

/// One syllabus (`/syllabus/:id`): overall and per-unit / per-topic progress, tickable topics and sub-topics (optimistic, rolled back on
/// failure) with who / when covered and optional notes, publish to parents, the behind-schedule flag and each topic's lessons (add / edit /
/// delete). Every write action shows only for users who may write ([SyllabusController.canWrite]). Approve / delete / structure edits /
/// enrollments are not offered.
class SyllabusDetailScreen extends GetView<SyllabusDetailController> {
  const SyllabusDetailScreen({super.key});

  SyllabusController get list => controller.list;

  @override
  Widget build(BuildContext context) {
    return EmScaffold(
      appBar: EmAppBar(title: 'Syllabus'),
      body: Obx(() {
        final c = controller;
        // The list controller owns the syllabus after the first load (ticks update it), so read it reactively; the detail state covers the
        // loading / forbidden / not-mine / error cases.
        final fromList = list.byId(c.id);
        final state = fromList != null ? SectionState<Syllabus>.data(fromList) : c.state.value;
        final expanded = c.expanded.toSet();
        final pending = list.pending.toSet();
        final busy = list.busy.toSet();
        final write = list.canWrite;
        return ScreenStateView<Syllabus>(
          state: state,
          onRefresh: () => c.load(force: true),
          onRetry: () => c.load(force: true),
          emptyTitle: 'Not found',
          builder: (s) => _content(context, s, expanded, pending, busy, write),
        );
      }),
    );
  }

  void _snack(BuildContext context, String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));

  Future<void> _tick(BuildContext context, Future<MarkResult> f, {VoidCallback? addNote}) async {
    final r = await f;
    if (!context.mounted) return;
    if (r is MarkFailed) {
      _snack(context, r.failure.message);
    } else if (r is MarkOk && addNote != null) {
      // A plain tap marks at once; the note is an optional follow-up, offered once.
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: const Text('Marked as covered'), action: SnackBarAction(label: 'Add note', onPressed: addNote)));
    }
  }

  /// Runs a write; a failure shows the server's own message, a success the [done] toast.
  Future<bool> _run(BuildContext context, Future<SyllabusWrite> f, String done) async {
    final r = await f;
    if (!context.mounted) return r.ok;
    if (r.ok) {
      ToastUtil.showToast(done);
    } else {
      _snack(context, r.failure!.message);
    }
    return r.ok;
  }

  Future<void> _togglePublish(BuildContext context, Syllabus s) async {
    final publish = !s.published;
    final ok = await showSyllabusConfirmSheet(
      context,
      title: publish ? 'Publish to parents?' : 'Unpublish this syllabus?',
      message: publish
          ? "Parents of ${s.classLabel} will be able to see this syllabus and its coverage. They'll get a notification the first time it's published."
          : 'Parents will no longer see this syllabus.',
      confirmLabel: publish ? 'Publish' : 'Unpublish',
    );
    if (!ok || !context.mounted) return;
    await _run(context, list.setPublished(s.id, publish), publish ? 'Published to parents' : 'Unpublished');
  }

  Future<void> _toggleBehind(BuildContext context, Syllabus s) =>
      _run(context, list.setBehind(s.id, !s.isBehind), s.isBehind ? 'Behind-schedule flag cleared' : 'Marked as behind schedule');

  Future<void> _editNote(BuildContext context, Syllabus s, SyllabusUnit u, SyllabusTopic t) async {
    final r = await showTopicNoteSheet(context, topicName: t.name, initialNotes: t.notes, initialLessons: t.actualLessonsUsed, estimatedLessons: t.estimatedLessons);
    if (r == null || !context.mounted) return;
    await _run(context, list.saveTopicNote(s.id, u.no, t.no, notes: r.notes, lessonsUsed: r.lessonsUsed), 'Note saved');
  }

  Future<void> _addLesson(BuildContext context, Syllabus s, SyllabusUnit u, SyllabusTopic t) async {
    final d = await showLessonSheet(context);
    if (d == null || !context.mounted) return;
    await _run(context, list.addLesson(s.id, u.no, t.no, d), 'Lesson added');
  }

  Future<void> _editLesson(BuildContext context, Syllabus s, SyllabusUnit u, SyllabusTopic t, SyllabusLesson l) async {
    final d = await showLessonSheet(context, existing: l);
    if (d == null || !context.mounted) return;
    await _run(context, list.updateLesson(s.id, u.no, t.no, l.no, d), 'Lesson saved');
  }

  Future<void> _deleteLesson(BuildContext context, Syllabus s, SyllabusUnit u, SyllabusTopic t, SyllabusLesson l) async {
    final ok = await showSyllabusConfirmSheet(
      context,
      title: 'Delete this lesson?',
      message: '"${l.title.isEmpty ? 'Untitled lesson' : l.title}" will be removed from this topic${l.dueDate != null ? ', together with the homework entry created from its due date' : ''}. This cannot be undone.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await _run(context, list.deleteLesson(s.id, u.no, t.no, l.no), 'Lesson deleted');
  }

  List<Widget> _content(BuildContext context, Syllabus s, Set<String> expanded, Set<String> pending, Set<String> busy, bool write) {
    final p = s.progress;
    final publishBusy = busy.contains('publish:${s.id}');
    final behindBusy = busy.contains('behind:${s.id}');
    return [
      Text(s.subjectName, key: const Key('syl_title'), style: EmType.title.copyWith(color: EmColors.ink)),
      const SizedBox(height: EmSpacing.s4),
      Text([s.classLabel, s.term, s.academicYearLabel].where((e) => e.isNotEmpty).join(' · '), style: EmType.body.copyWith(color: EmColors.textSecondary, fontWeight: FontWeight.w400)),
      const SizedBox(height: EmSpacing.s8),
      Wrap(spacing: EmSpacing.s8, runSpacing: EmSpacing.s8, children: [
        s.published
            ? const AppTag('PUBLISHED TO PARENTS', key: Key('syl_published_tag'), style: EmTone.success)
            : const AppTag('NOT PUBLISHED', key: Key('syl_unpublished_tag'), style: EmTone.neutral),
        if (s.status == 'archived') const AppTag('ARCHIVED', style: EmTone.neutral),
      ]),
      const SizedBox(height: EmSpacing.row),
      if (s.isBehind) NoteBox(boxKey: const Key('syl_behind'), icon: Icons.schedule_rounded, title: 'Behind schedule', body: write ? 'This syllabus is flagged as behind schedule.' : 'Your school has flagged this syllabus as behind schedule.', tone: EmTone.error),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ProgressBlock(progress: p, barKey: const Key('syl_overall_bar')),
          const SizedBox(height: EmSpacing.row),
          if (s.teacherName.isNotEmpty) InfoLine(icon: Icons.person_outline_rounded, text: s.teacherName),
          if (s.totalWeeks > 0) InfoLine(icon: Icons.date_range_rounded, text: '${s.totalWeeks} weeks planned'),
          if (s.lastTrackedAt != null) InfoLine(icon: Icons.update_rounded, text: 'Last updated ${instantText(s.lastTrackedAt!)}'),
        ]),
      ),
      if (write) ...[
        const SizedBox(height: EmSpacing.s8),
        s.published
            ? EmSecondaryButton(key: const Key('syl_unpublish'), expand: true, icon: Icons.visibility_off_outlined, label: 'Unpublish', loading: publishBusy, onPressed: publishBusy ? null : () => _togglePublish(context, s))
            : EmPrimaryButton(key: const Key('syl_publish'), icon: Icons.campaign_outlined, label: 'Publish to parents', loading: publishBusy, onPressed: publishBusy ? null : () => _togglePublish(context, s)),
        const SizedBox(height: EmSpacing.s8),
        EmSecondaryButton(key: const Key('syl_behind_toggle'), expand: true, icon: Icons.schedule_rounded, label: s.isBehind ? 'Clear behind schedule' : 'Mark as behind schedule', loading: behindBusy, onPressed: behindBusy ? null : () => _toggleBehind(context, s)),
      ],
      const SizedBox(height: EmSpacing.s8),
      EmSecondaryButton(key: const Key('syl_open_planner'), expand: true, icon: Icons.date_range_rounded, label: 'Weekly planner', onPressed: () => Get.toNamed(Routes.syllabusWeeklyPlanner)),
      const SizedBox(height: EmSpacing.s8),
      if (s.units.isEmpty) const AppEmptyView(key: Key('syl_no_units'), icon: Icons.list_alt_rounded, title: 'No topics yet', subtitle: 'The school has not added units and topics to this syllabus.'),
      for (final u in s.units) ...[
        Padding(
          padding: const EdgeInsets.only(top: EmSpacing.s8, bottom: EmSpacing.s8),
          child: Row(children: [
            Expanded(child: Text('Unit ${u.no}: ${u.name}', style: EmType.bodyLarge.copyWith(color: EmColors.ink))),
            Text(u.progress.total == 0 ? '' : '${u.progress.percent}%', key: ValueKey('syl_unit_pct_${u.no}'), style: EmType.valueSmall.copyWith(color: EmColors.textSecondary)),
          ]),
        ),
        for (final t in u.topics) _topic(context, s, u, t, expanded, pending, write),
      ],
      const SizedBox(height: EmSpacing.s4),
      Text(
        write
            ? (s.published ? 'Ticking a topic updates the coverage parents can see.' : 'Ticking a topic tells the school that you covered it. Parents see coverage once you publish.')
            : 'You can view this syllabus but not change it.',
        key: const Key('syl_footnote'),
        style: EmType.caption.copyWith(color: EmColors.textSecondary),
      ),
    ];
  }

  Widget _topic(BuildContext context, Syllabus s, SyllabusUnit u, SyllabusTopic t, Set<String> expanded, Set<String> pending, bool write) {
    final c = controller;
    final open = expanded.contains(SyllabusDetailController.topicKey(u.no, t.no));
    final expandable = t.hasSubTopics || t.lessons.isNotEmpty || write;
    final topicBusy = pending.contains('s:${s.id}:${u.no}:${t.no}:-');
    final covered = t.covered;
    final lessonBusy = list.busy.contains('lesson:${s.id}');
    return AppCard(
      key: ValueKey('topic_${u.no}_${t.no}'),
      padding: const EdgeInsetsDirectional.fromSTEB(EmSpacing.s4, EmSpacing.s4, EmSpacing.s12, EmSpacing.s4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (t.hasSubTopics)
            SizedBox(
              width: EmSpacing.minTouch,
              height: EmSpacing.minTouch,
              child: Center(child: Icon(covered ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, size: 24, key: ValueKey('topic_state_${u.no}_${t.no}'), color: covered ? EmColors.success : EmColors.textSecondary)),
            )
          else
            KeyedSubtree(
              key: ValueKey('tick_topic_${u.no}_${t.no}'),
              child: CoverageBox(
                enabled: write,
                covered: covered,
                busy: topicBusy,
                onTap: () => _tick(context, list.markTopic(s.id, u.no, t.no, !covered), addNote: covered ? null : () => _editNote(context, s, u, t)),
              ),
            ),
          Expanded(
            child: InkWell(
              onTap: expandable ? () => c.toggleTopic(u.no, t.no) : null,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: EmSpacing.minTouch),
                child: Row(children: [
                  Expanded(child: Text('${t.no}. ${t.name}', maxLines: 3, overflow: TextOverflow.ellipsis, style: EmType.body.copyWith(color: EmColors.ink, fontWeight: FontWeight.w600))),
                  if (t.hasSubTopics) Text('${t.progress.covered}/${t.progress.total}', key: ValueKey('topic_count_${u.no}_${t.no}'), style: EmType.valueSmall.copyWith(color: EmColors.textSecondary)),
                  if (expandable) ExcludeSemantics(child: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: EmColors.textSecondary)),
                ]),
              ),
            ),
          ),
        ]),
        if (covered && (t.coveredDate != null || t.coveredBy.isNotEmpty))
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(EmSpacing.s8, 0, EmSpacing.s4, EmSpacing.s8),
            child: Text(_coveredLine(t.coveredDate, t.coveredBy), key: ValueKey('topic_covered_${u.no}_${t.no}'), style: EmType.caption.copyWith(color: EmColors.textSecondary)),
          ),
        if (!t.hasSubTopics && covered && (t.notes.isNotEmpty || t.actualLessonsUsed != null))
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(EmSpacing.s8, 0, EmSpacing.s4, EmSpacing.s8),
            child: Text(
              [if (t.notes.isNotEmpty) 'Note: ${t.notes}', if (t.actualLessonsUsed != null) 'Lessons used: ${t.actualLessonsUsed}'].join('\n'),
              key: ValueKey('topic_note_${u.no}_${t.no}'),
              style: EmType.caption.copyWith(color: EmColors.textSecondary),
            ),
          ),
        if (write && !t.hasSubTopics && covered)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: EmSpacing.s4),
              child: EmTextAction(
                key: ValueKey('topic_note_btn_${u.no}_${t.no}'),
                icon: Icons.edit_note_rounded,
                label: t.notes.isEmpty && t.actualLessonsUsed == null ? 'Add note' : 'Edit note',
                onPressed: pending.contains('s:${s.id}:${u.no}:${t.no}:-') ? null : () => _editNote(context, s, u, t),
              ),
            ),
          ),
        if (t.hasSubTopics)
          Padding(padding: const EdgeInsetsDirectional.fromSTEB(EmSpacing.s8, 0, EmSpacing.s4, EmSpacing.s8), child: AppProgressBar(percent: t.progress.percent, color: t.progress.isComplete ? EmColors.success : EmColors.primary)),
        if (open && t.hasSubTopics)
          for (final sub in t.subTopics)
            Column(key: ValueKey('sub_${u.no}_${t.no}_${sub.no}'), crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const SizedBox(width: EmSpacing.s16),
                KeyedSubtree(
                  key: ValueKey('tick_sub_${u.no}_${t.no}_${sub.no}'),
                  child: CoverageBox(enabled: write, covered: sub.isCovered, busy: pending.contains('s:${s.id}:${u.no}:${t.no}:${sub.no}'), onTap: () => _tick(context, list.markSubTopic(s.id, u.no, t.no, sub.no, !sub.isCovered))),
                ),
                Expanded(child: Text(sub.name, style: EmType.body.copyWith(color: EmColors.ink, fontWeight: FontWeight.w400))),
                if (sub.plannedWeek != null) ...[const SizedBox(width: EmSpacing.s8), AppTag('WEEK ${sub.plannedWeek}', style: EmTone.neutral)],
              ]),
              if (sub.isCovered && (sub.coveredDate != null || sub.coveredBy.isNotEmpty))
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: EmSpacing.s16 + EmSpacing.minTouch, bottom: EmSpacing.s4),
                  child: Text(_coveredLine(sub.coveredDate, sub.coveredBy), key: ValueKey('sub_covered_${u.no}_${t.no}_${sub.no}'), style: EmType.caption.copyWith(color: EmColors.textSecondary)),
                ),
              if (sub.isCovered && sub.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: EmSpacing.s16 + EmSpacing.minTouch, bottom: EmSpacing.s4),
                  child: Text('Note: ${sub.notes}', key: ValueKey('sub_note_${u.no}_${t.no}_${sub.no}'), style: EmType.caption.copyWith(color: EmColors.textSecondary)),
                ),
            ]),
        if (open && (t.lessons.isNotEmpty || write)) ...[
          Padding(padding: const EdgeInsetsDirectional.fromSTEB(EmSpacing.s8, EmSpacing.s8, 0, EmSpacing.s4), child: Text('LESSONS', style: EmType.label.copyWith(color: EmColors.textSecondary))),
          if (t.lessons.isEmpty) Padding(padding: const EdgeInsetsDirectional.fromSTEB(EmSpacing.s8, 0, 0, EmSpacing.s4), child: Text('No lessons yet.', key: ValueKey('lessons_empty_${u.no}_${t.no}'), style: EmType.caption.copyWith(color: EmColors.textSecondary))),
          for (final l in t.lessons) _lesson(context, s, u, t, l, write, lessonBusy),
          if (write)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: EmTextAction(key: ValueKey('lesson_add_${u.no}_${t.no}'), icon: Icons.add_rounded, label: 'Add lesson', onPressed: lessonBusy ? null : () => _addLesson(context, s, u, t)),
            ),
        ],
      ]),
    );
  }

  static String _coveredLine(DateTime? date, String by) => [
        if (date != null) 'Covered ${fullDay(date.toLocal())}',
        if (by.isNotEmpty) (date != null ? 'by $by' : 'Covered by $by'),
      ].join(' ');

  Widget _lesson(BuildContext context, Syllabus s, SyllabusUnit u, SyllabusTopic t, SyllabusLesson l, bool write, bool busy) {
    final icon = switch (l.type) {
      'video' => Icons.play_circle_outline_rounded,
      'document' => Icons.description_outlined,
      'reading' => Icons.menu_book_outlined,
      _ => Icons.link_rounded,
    };
    final meta = [
      if (l.type.isNotEmpty) LessonDraft.typeLabel(l.type),
      if (l.releaseDate != null) 'Available ${lessonDayText(l.releaseDate!)}',
      if (l.dueDate != null) 'Due ${lessonDayText(l.dueDate!)}',
    ].join(' · ');
    return Row(key: ValueKey('lesson_${u.no}_${t.no}_${l.no}'), children: [
      Expanded(
        child: InkWell(
          onTap: l.link.isEmpty
              ? null
              : () async {
                  final ok = await controller.openLesson(l);
                  if (!ok && context.mounted) _snack(context, "Couldn't open this link.");
                },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: EmSpacing.minTouch),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: EmSpacing.s8, vertical: EmSpacing.s4),
              child: Row(children: [
                ExcludeSemantics(child: Icon(icon, size: 20, color: EmColors.primary)),
                const SizedBox(width: EmSpacing.s8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(l.title.isEmpty ? '(Untitled lesson)' : l.title, style: EmType.body.copyWith(color: EmColors.primary, fontWeight: FontWeight.w600)),
                    if (meta.isNotEmpty) Text(meta, key: ValueKey('lesson_meta_${u.no}_${t.no}_${l.no}'), style: EmType.caption.copyWith(color: EmColors.textSecondary)),
                  ]),
                ),
                if (l.link.isNotEmpty) const ExcludeSemantics(child: Icon(Icons.open_in_new_rounded, size: 18, color: EmColors.textSecondary)),
              ]),
            ),
          ),
        ),
      ),
      if (write) ...[
        IconButton(
          key: ValueKey('lesson_edit_${u.no}_${t.no}_${l.no}'),
          tooltip: 'Edit lesson',
          constraints: const BoxConstraints(minWidth: EmSpacing.minTouch, minHeight: EmSpacing.minTouch),
          onPressed: busy ? null : () => _editLesson(context, s, u, t, l),
          icon: const Icon(Icons.edit_outlined, size: 20),
        ),
        IconButton(
          key: ValueKey('lesson_delete_${u.no}_${t.no}_${l.no}'),
          tooltip: 'Delete lesson',
          constraints: const BoxConstraints(minWidth: EmSpacing.minTouch, minHeight: EmSpacing.minTouch),
          onPressed: busy ? null : () => _deleteLesson(context, s, u, t, l),
          icon: const Icon(Icons.delete_outline_rounded, size: 20, color: EmColors.error),
        ),
      ],
    ]);
  }
}

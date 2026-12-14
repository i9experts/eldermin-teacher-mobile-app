import 'package:flutter/material.dart';
import '../../../../core/design/design.dart';
import '../../../../core/models/academic/syllabus_models.dart';
import '../../../../core/utils/classroom_format.dart';
import '../../../../core/widgets/app_date_picker.dart';

/// A calendar day sent to / read from the server as `YYYY-MM-DD` (stored at midnight UTC): shown by its UTC y/m/d so the day never shifts
/// with the device timezone.
String lessonDayText(DateTime d) => fullDay(DateTime(d.toUtc().year, d.toUtc().month, d.toUtc().day));

/// Confirm bottom sheet: resolves true only on the confirm button (Cancel / swipe down / back resolve false).
Future<bool> showSyllabusConfirmSheet(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final r = await EmBottomSheet.show<bool>(
    context,
    title: title,
    child: Text(message, key: const Key('syl_confirm_message'), style: EmType.body.copyWith(color: EmColors.textSecondary, fontWeight: FontWeight.w400)),
    footer: Builder(
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
        EmPrimaryButton(key: const Key('syl_confirm_ok'), label: confirmLabel, destructive: destructive, onPressed: () => Navigator.of(ctx).pop(true)),
        const SizedBox(height: EmSpacing.s8),
        EmSecondaryButton(key: const Key('syl_confirm_cancel'), label: 'Cancel', expand: true, onPressed: () => Navigator.of(ctx).pop(false)),
      ]),
    ),
  );
  return r ?? false;
}

/// Optional notes + lessons used on a topic (`MarkTopicDto.notes` / `actualLessonsUsed`).
class TopicNoteResult {
  final String notes;
  final int? lessonsUsed;
  const TopicNoteResult(this.notes, this.lessonsUsed);
}

/// "Add a note" sheet for a topic WITHOUT sub-topics. Skippable: Skip / swipe down resolve null; Save needs at least one value.
Future<TopicNoteResult?> showTopicNoteSheet(
  BuildContext context, {
  required String topicName,
  String initialNotes = '',
  int? initialLessons,
  int estimatedLessons = 0,
}) {
  return EmBottomSheet.show<TopicNoteResult>(
    context,
    title: 'Note for this topic',
    child: _TopicNoteForm(topicName: topicName, initialNotes: initialNotes, initialLessons: initialLessons, estimatedLessons: estimatedLessons),
  );
}

class _TopicNoteForm extends StatefulWidget {
  final String topicName;
  final String initialNotes;
  final int? initialLessons;
  final int estimatedLessons;
  const _TopicNoteForm({required this.topicName, required this.initialNotes, required this.initialLessons, required this.estimatedLessons});

  @override
  State<_TopicNoteForm> createState() => _TopicNoteFormState();
}

class _TopicNoteFormState extends State<_TopicNoteForm> {
  late final TextEditingController _notes = TextEditingController(text: widget.initialNotes);
  late final TextEditingController _lessons = TextEditingController(text: widget.initialLessons?.toString() ?? '');
  String? _error;

  @override
  void dispose() {
    _notes.dispose();
    _lessons.dispose();
    super.dispose();
  }

  void _save() {
    final notes = _notes.text.trim();
    final raw = _lessons.text.trim();
    int? lessons;
    if (raw.isNotEmpty) {
      lessons = int.tryParse(raw);
      if (lessons == null || lessons < 0 || lessons > 999) {
        setState(() => _error = 'Enter a whole number of lessons, for example 3.');
        return;
      }
    }
    if (notes.isEmpty && lessons == null) {
      setState(() => _error = 'Write a note or the lessons used, or tap Skip.');
      return;
    }
    Navigator.of(context).pop(TopicNoteResult(notes, lessons));
  }

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(widget.topicName, maxLines: 2, overflow: TextOverflow.ellipsis, style: EmType.body.copyWith(color: EmColors.textSecondary, fontWeight: FontWeight.w400)),
      const SizedBox(height: EmSpacing.row),
      EmTextField(key: const Key('syl_note_text'), label: 'Notes (optional)', controller: _notes, maxLines: 4, textCapitalization: TextCapitalization.sentences),
      const SizedBox(height: EmSpacing.row),
      EmTextField(
        key: const Key('syl_note_lessons'),
        label: 'Lessons used (optional)',
        controller: _lessons,
        keyboardType: TextInputType.number,
        helper: widget.estimatedLessons > 0 ? 'Planned: ${widget.estimatedLessons}' : null,
      ),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: EmSpacing.s8), child: Text(_error!, key: const Key('syl_note_error'), style: EmType.caption.copyWith(color: EmColors.error))),
      const SizedBox(height: EmSpacing.s16),
      EmPrimaryButton(key: const Key('syl_note_save'), label: 'Save note', onPressed: _save),
      const SizedBox(height: EmSpacing.s8),
      EmSecondaryButton(key: const Key('syl_note_skip'), label: 'Skip', expand: true, onPressed: () => Navigator.of(context).pop()),
    ]);
  }
}

/// Add (`existing == null`) or edit a lesson. URL-based: video, document, reading and link lessons all carry a web link.
Future<LessonDraft?> showLessonSheet(BuildContext context, {SyllabusLesson? existing}) {
  return EmBottomSheet.show<LessonDraft>(
    context,
    title: existing == null ? 'Add a lesson' : 'Edit lesson',
    child: _LessonForm(existing: existing),
  );
}

class _LessonForm extends StatefulWidget {
  final SyllabusLesson? existing;
  const _LessonForm({this.existing});

  @override
  State<_LessonForm> createState() => _LessonFormState();
}

class _LessonFormState extends State<_LessonForm> {
  late final TextEditingController _title = TextEditingController(text: widget.existing?.title ?? '');
  late final TextEditingController _url = TextEditingController(text: widget.existing?.url ?? '');
  late final TextEditingController _desc = TextEditingController(text: widget.existing?.description ?? '');
  late String _type = LessonDraft.types.contains(widget.existing?.type) ? widget.existing!.type : 'video';
  DateTime? _due;
  DateTime? _release;
  String? _titleError;
  String? _urlError;

  @override
  void initState() {
    super.initState();
    _due = _day(widget.existing?.dueDate);
    _release = _day(widget.existing?.releaseDate);
  }

  static DateTime? _day(DateTime? d) => d == null ? null : DateTime(d.toUtc().year, d.toUtc().month, d.toUtc().day);

  @override
  void dispose() {
    _title.dispose();
    _url.dispose();
    _desc.dispose();
    super.dispose();
  }

  /// An uploaded-document lesson (created on the web) has a `fileUrl` and no `url`: editing it may leave the link empty.
  bool get _hasFile => (widget.existing?.fileUrl ?? '').isNotEmpty;

  void _save() {
    final title = _title.text.trim();
    final url = _url.text.trim();
    String? titleError;
    String? urlError;
    if (title.isEmpty) titleError = 'Enter a title.';
    if (url.isEmpty) {
      if (!_hasFile) urlError = 'Enter the link to the lesson.';
    } else {
      final u = Uri.tryParse(url);
      if (u == null || !(u.scheme == 'https' || u.scheme == 'http') || u.host.isEmpty) urlError = 'Enter a web link starting with https://';
    }
    if (titleError != null || urlError != null) {
      setState(() {
        _titleError = titleError;
        _urlError = urlError;
      });
      return;
    }
    Navigator.of(context).pop(LessonDraft(title: title, type: _type, url: url, description: _desc.text, dueDate: _due, releaseDate: _release));
  }

  Future<void> _pick(bool due) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final p = await showAppDatePicker(context, initialDate: (due ? _due : _release) ?? today, firstDate: DateTime(today.year - 1), lastDate: DateTime(today.year + 2, 12, 31));
    if (p == null || !mounted) return;
    setState(() => due ? _due = p : _release = p);
  }

  Widget _dateRow({required bool due}) {
    final v = due ? _due : _release;
    final label = due ? 'Due date (optional)' : 'Available from (optional)';
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      Expanded(
        child: EmSelectField(
          key: Key(due ? 'syl_lesson_due' : 'syl_lesson_release'),
          icon: due ? Icons.event_rounded : Icons.lock_clock_rounded,
          title: v == null ? null : '$label: ${fullDay(v)}',
          placeholder: label,
          trailingIcon: null,
          onTap: () => _pick(due),
        ),
      ),
      if (v != null)
        IconButton(
          key: Key(due ? 'syl_lesson_due_clear' : 'syl_lesson_release_clear'),
          tooltip: 'Clear date',
          constraints: const BoxConstraints(minWidth: EmSpacing.minTouch, minHeight: EmSpacing.minTouch),
          onPressed: () => setState(() => due ? _due = null : _release = null),
          icon: const Icon(Icons.close_rounded),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      EmTextField(key: const Key('syl_lesson_title'), label: 'Title', controller: _title, errorText: _titleError, textCapitalization: TextCapitalization.sentences, onChanged: (_) => _titleError == null ? null : setState(() => _titleError = null)),
      const SizedBox(height: EmSpacing.row),
      Text('Type', style: EmType.label.copyWith(color: EmColors.textSecondary)),
      const SizedBox(height: EmSpacing.s8),
      Wrap(spacing: EmSpacing.s8, runSpacing: EmSpacing.s8, children: [
        for (final t in LessonDraft.types) EmChip(key: Key('syl_lesson_type_$t'), label: LessonDraft.typeLabel(t), selected: _type == t, onTap: () => setState(() => _type = t)),
      ]),
      const SizedBox(height: EmSpacing.row),
      EmTextField(
        key: const Key('syl_lesson_url'),
        label: 'Link',
        hint: 'https://',
        controller: _url,
        keyboardType: TextInputType.url,
        errorText: _urlError,
        helper: _hasFile && _url.text.isEmpty ? 'This lesson has an uploaded file. A link is optional.' : null,
        onChanged: (_) => _urlError == null ? null : setState(() => _urlError = null),
      ),
      const SizedBox(height: EmSpacing.row),
      EmTextField(key: const Key('syl_lesson_desc'), label: 'Description (optional)', controller: _desc, maxLines: 3, textCapitalization: TextCapitalization.sentences),
      const SizedBox(height: EmSpacing.row),
      _dateRow(due: false),
      const SizedBox(height: EmSpacing.s8),
      _dateRow(due: true),
      const SizedBox(height: EmSpacing.s16),
      EmPrimaryButton(key: const Key('syl_lesson_save'), label: widget.existing == null ? 'Add lesson' : 'Save changes', onPressed: _save),
      const SizedBox(height: EmSpacing.s8),
      EmSecondaryButton(key: const Key('syl_lesson_cancel'), label: 'Cancel', expand: true, onPressed: () => Navigator.of(context).pop()),
    ]);
  }
}

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../../core/models/academic/syllabus_models.dart';
import '../../../../core/widgets/app_widgets.dart';
import '../../../../core/widgets/screen_state_view.dart';
import '../../../routes/app_routes.dart';
import '../../home/models/section_state.dart';
import '../../homework/views/widgets/homework_widgets.dart' show FilterChipsRow;
import '../controllers/syllabus_controller.dart';
import 'widgets/syllabus_widgets.dart';
import '../../../../core/design/design.dart';

/// My syllabi (`/syllabus`): coverage progress per subject and class, behind-schedule and published-to-parents state on each card, filters
/// (All / Behind / Completed / Not published) and the weekly planner entry.
class SyllabusScreen extends GetView<SyllabusController> {
  const SyllabusScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return EmScaffold(
      appBar: EmAppBar(title: 'Syllabus'),
      body: Obx(_body),
    );
  }

  Widget _body() {
    final c = controller;
    final state = c.state.value;
    final filter = c.filter.value;
    final visible = c.filtered;
    final all = c.items.length;
    return ScreenStateView<List<Syllabus>>(
      state: c.canView ? state : const SectionState<List<Syllabus>>.forbidden(),
      onRefresh: c.reload,
      onRetry: () => c.load(force: true),
      emptyIcon: Icons.checklist_rounded,
      emptyTitle: 'No syllabus for your classes yet',
      emptySubtitle: 'Your school adds a syllabus per subject and class. Once one is assigned to you or to a class you teach, it appears here.',
      header: [
        EmCaptionLine(state.hasData ? '$all ${all == 1 ? 'syllabus' : 'syllabi'}' : 'Coverage tracking'),
        if (c.canView && state.status != SectionStatus.forbidden)
          Padding(
            padding: const EdgeInsets.only(bottom: EmSpacing.row),
            child: EmListRow(
              key: const Key('syl_planner_card'),
              icon: Icons.date_range_rounded,
              title: 'Weekly planner',
              trailing: const Icon(Icons.chevron_right_rounded, color: EmColors.textSecondary),
              onTap: () => Get.toNamed(Routes.syllabusWeeklyPlanner),
            ),
          ),
        if (state.hasData)
          FilterChipsRow(chips: [
            for (final f in SyllabusFilter.values) (f.label, c.countFor(f), f == filter, () => c.setFilter(f), f.name),
          ]),
        if (state.hasData) const SizedBox(height: EmSpacing.row),
      ],
      builder: (_) {
        if (visible.isEmpty) {
          return [Padding(padding: const EdgeInsets.only(top: EmSpacing.s24), child: AppEmptyView(key: const Key('syl_filter_empty'), icon: Icons.filter_alt_off_outlined, title: switch (filter) {
            SyllabusFilter.behind => 'No syllabus is behind schedule',
            SyllabusFilter.completed => 'No syllabus is completed yet',
            SyllabusFilter.notPublished => 'Every syllabus is published',
            SyllabusFilter.all => 'No syllabus',
          }))];
        }
        return [for (final s in visible) SyllabusTile(syllabus: s, onTap: () => Get.toNamed(Routes.syllabusDetailOf(s.id)))];
      },
    );
  }
}

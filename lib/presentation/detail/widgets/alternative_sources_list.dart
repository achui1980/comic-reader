import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/data/local/work_group_store.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// Shows links to the same work on other data sources, discovered via
/// [WorkGroupStore]. Renders nothing if no group is found or if the group
/// has no other members.
///
/// [inErrorState] changes the visual style to fit the centred error layout.
class AlternativeSourcesList extends StatefulWidget {
  final String sourceId;
  final String mangaId;
  final bool inErrorState;

  const AlternativeSourcesList({
    super.key,
    required this.sourceId,
    required this.mangaId,
    this.inErrorState = false,
  });

  @override
  State<AlternativeSourcesList> createState() =>
      _AlternativeSourcesListState();
}

class _AlternativeSourcesListState extends State<AlternativeSourcesList> {
  final WorkGroupStore _store = GetIt.instance<WorkGroupStore>();
  WorkGroup? _group;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final group =
        await _store.findByMember(widget.sourceId, widget.mangaId);
    if (!mounted) return;
    setState(() {
      _group = group;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox.shrink();
    final group = _group;
    if (group == null) return const SizedBox.shrink();

    final others = group.members
        .where((m) =>
            m.sourceId != widget.sourceId || m.mangaId != widget.mangaId)
        .toList();
    if (others.isEmpty) return const SizedBox.shrink();

    if (widget.inErrorState) {
      return Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          children: [
            const Text(
              '当前源无法加载，可尝试其他数据源：',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.center,
              children: others
                  .map((m) => _SourceChip(member: m))
                  .toList(),
            ),
          ],
        ),
      );
    }

    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.device_hub, size: 16, color: Colors.teal),
            const SizedBox(width: 6),
            Text(
              '其他数据源',
              style: theme.textTheme.titleSmall?.copyWith(
                color: Colors.teal,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: others.map((m) => _SourceChip(member: m)).toList(),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _SourceChip extends StatelessWidget {
  final WorkGroupMember member;

  const _SourceChip({required this.member});

  @override
  Widget build(BuildContext context) {
    // Resolve the human-readable source name from the registry (if available).
    final registry = GetIt.instance<SourceRegistry>();
    final sourceName =
        registry.get(member.sourceId)?.name ?? member.sourceId;

    return ActionChip(
      label: Text(sourceName, style: const TextStyle(fontSize: 11)),
      avatar: const Icon(Icons.open_in_new, size: 14),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onPressed: () =>
          context.push(AppRoutes.detailPath(member.sourceId, member.mangaId)),
    );
  }
}

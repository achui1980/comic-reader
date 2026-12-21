import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/work_group_store.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';

import 'bloc/search_cubit.dart';
import 'bloc/search_state.dart';
import 'widgets/aggregate_results.dart';
import 'widgets/search_controls.dart';
import 'widgets/single_source_results.dart';

class SearchScreen extends StatelessWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final getIt = GetIt.instance;
    return BlocProvider(
      create: (_) => SearchCubit(
        repository: getIt<MangaRepository>(),
        registry: getIt<SourceRegistry>(),
        aiService: getIt.isRegistered<AiService>() ? getIt<AiService>() : null,
        workGroupStore: getIt.isRegistered<WorkGroupStore>()
            ? getIt<WorkGroupStore>()
            : null,
        settingsStore: getIt.isRegistered<SettingsStore>()
            ? getIt<SettingsStore>()
            : null,
      )..init(),
      child: const _SearchView(),
    );
  }
}

class _SearchView extends StatefulWidget {
  const _SearchView();

  @override
  State<_SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<_SearchView> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit(BuildContext context, String value) {
    final cubit = context.read<SearchCubit>();
    cubit.submitQuery(value);
  }

  void _selectHistory(BuildContext context, String query) {
    _controller.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _submit(context, query);
  }

  void _clearInput(BuildContext context) {
    _controller.clear();
    context.read<SearchCubit>().clearSearch();
  }

  void _showSourcePicker(BuildContext context, SearchCubit cubit) {
    final sources = cubit.registry.enabled;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        shrinkWrap: true,
        itemCount: sources.length,
        itemBuilder: (ctx, i) => ListTile(
          title: Text(sources[i].name),
          subtitle: Text(sources[i].description ?? ''),
          onTap: () {
            Navigator.pop(ctx);
            cubit.changeSource(sources[i].id);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            return TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: '搜索漫画...',
                border: InputBorder.none,
                suffixIcon: value.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: '清空',
                        onPressed: () => _clearInput(context),
                      )
                    : null,
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (text) => _submit(context, text),
            );
          },
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search),
            onPressed: () => _submit(context, _controller.text),
          ),
        ],
      ),
      body: Column(
        children: [
          // Aggregate / single-source toggle & filters
          BlocBuilder<SearchCubit, SearchState>(
            buildWhen: (prev, curr) =>
                prev.aggregateMode != curr.aggregateMode ||
                prev.sourceId != curr.sourceId ||
                prev.filters != curr.filters ||
                prev.aiMode != curr.aiMode ||
                prev.aiInterpretation != curr.aiInterpretation,
            builder: (context, state) {
              final cubit = context.read<SearchCubit>();
              final activeSource = cubit.registry.get(state.sourceId);
              final filters = activeSource?.searchFilters ?? const [];
              return Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SearchModeToggle(
                          aggregateMode: state.aggregateMode,
                          onChanged: (aggregate) =>
                              cubit.setAggregateMode(aggregate),
                        ),
                        const Spacer(),
                        SearchAiToggle(
                          aiMode: state.aiMode,
                          onChanged: (v) => cubit.setAiMode(v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (!state.aggregateMode) ...[
                      GestureDetector(
                        onTap: () => _showSourcePicker(context, cubit),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.source_outlined,
                                size: 16, color: Colors.grey),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                activeSource?.name ?? '选择源',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 13, color: Colors.blue),
                              ),
                            ),
                            const Icon(Icons.arrow_drop_down,
                                size: 18, color: Colors.blue),
                          ],
                        ),
                      ),
                      if (filters.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final filter in filters)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: SearchFilterChip(
                                    option: filter,
                                    selectedValue: state.filters[filter.name] ??
                                        filter.defaultValue,
                                    onSelected: (val) =>
                                        cubit.updateFilter(filter.name, val),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ] else
                      const Text(
                        '聚合所有已启用源',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: Colors.grey),
                      ),
                    if (state.aiMode && state.aiInterpretation.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.auto_awesome,
                              size: 14, color: Colors.deepPurple),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              state.aiInterpretation,
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.deepPurple),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          const Divider(height: 1),
          Expanded(
            child: BlocBuilder<SearchCubit, SearchState>(
              buildWhen: (prev, curr) => prev.aggregateMode != curr.aggregateMode,
              builder: (context, state) {
                if (state.aggregateMode) {
                  return AggregateResults(
                    onSelectHistory: (q) => _selectHistory(context, q),
                  );
                }
                return SingleSourceResults(
                  onSelectHistory: (q) => _selectHistory(context, q),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

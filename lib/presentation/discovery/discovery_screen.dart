import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/core/utils/responsive.dart';
import 'package:comic_reader/presentation/common/manga_card.dart';
import 'package:comic_reader/presentation/common/login_dialog.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/presentation/common/cloudflare_dialog.dart';
import 'bloc/discovery_cubit.dart';
import 'bloc/discovery_state.dart';

class DiscoveryScreen extends StatelessWidget {
  const DiscoveryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => DiscoveryCubit(
        repository: GetIt.instance<MangaRepository>(),
        registry: GetIt.instance<SourceRegistry>(),
        settingsStore: GetIt.instance<SettingsStore>(),
      )..init(),
      child: const _DiscoveryView(),
    );
  }
}

class _DiscoveryView extends StatelessWidget {
  const _DiscoveryView();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('发现'),
        actions: [
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS)
            IconButton(
              icon: const Icon(Icons.menu_book_outlined),
              tooltip: '红果漫画',
              onPressed: () => context.push(AppRoutes.hongguoReader),
            ),
          BlocBuilder<DiscoveryCubit, DiscoveryState>(
            buildWhen: (previous, current) =>
                previous.viewMode != current.viewMode,
            builder: (context, state) {
              final isGrid = state.viewMode == DiscoveryViewMode.grid;
              return IconButton(
                icon: Icon(isGrid ? Icons.view_list : Icons.grid_view),
                tooltip: isGrid ? '切换到列表' : '切换到网格',
                onPressed: () =>
                    context.read<DiscoveryCubit>().toggleViewMode(),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.search),
            onPressed: () => context.push(AppRoutes.search),
          ),
        ],
      ),
      body: Responsive.constrainedContent(
        context: context,
        child: Column(
          children: [
            _buildFilterBar(context),
            Expanded(child: _buildContent(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(BuildContext context) {
    return BlocBuilder<DiscoveryCubit, DiscoveryState>(
      buildWhen: (prev, curr) =>
          prev.filterOptions != curr.filterOptions ||
          prev.filters != curr.filters ||
          prev.sourceId != curr.sourceId,
      builder: (context, state) {
        final cubit = context.read<DiscoveryCubit>();
        final registry = GetIt.instance<SourceRegistry>();
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              ActionChip(
                avatar: const Icon(Icons.source, size: 16),
                label: Text(registry.get(state.sourceId)?.shortName ?? '源'),
                onPressed: () => _showSourcePicker(context, registry, cubit),
              ),
              const SizedBox(width: 8),
              ...state.filterOptions.map((option) {
                final selected =
                    state.filters[option.name] ?? option.defaultValue;
                final selectedLabel =
                    option.choices
                        .where((c) => c.value == selected)
                        .map((c) => c.label)
                        .firstOrNull ??
                    option.label;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(
                      selectedLabel,
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: selected != option.defaultValue,
                    onSelected: (_) =>
                        _showFilterPicker(context, option, cubit),
                  ),
                );
              }),
            ],
          ),
        );
      },
    );
  }

  void _showSourcePicker(
    BuildContext context,
    SourceRegistry registry,
    DiscoveryCubit cubit,
  ) {
    final sources = registry.enabled;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        shrinkWrap: true,
        itemCount: sources.length,
        itemBuilder: (ctx, i) => ListTile(
          title: Text(sources[i].name),
          subtitle: Text(sources[i].description ?? ''),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (sources[i].needsProxy)
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Icon(Icons.vpn_lock, color: Colors.blue, size: 18),
                ),
              if (sources[i].requiresLogin && !sources[i].isAuthenticated)
                const Icon(Icons.login, color: Colors.orange, size: 18),
            ],
          ),
          onTap: () async {
            Navigator.pop(ctx);
            // If source requires login and is not authenticated, try auto-login
            if (sources[i].requiresLogin && !sources[i].isAuthenticated) {
              final result = await tryAutoLogin(sources[i]);
              if (!result) {
                // Auto-login failed, show manual dialog
                if (!context.mounted) return;
                final manual = await showLoginDialog(context, sources[i]);
                if (manual != true) return;
              }
            } else if (sources[i].isAuthenticated &&
                sources[i].needsSessionRefresh) {
              // Already authenticated but the token is nearing expiry:
              // proactively refresh silently. A failed refresh just falls
              // through to the normal lazy isAuthenticated check on the
              // next real API call, per design spec §3.3.
              await tryRefreshSession(sources[i]);
            }
            cubit.changeSource(sources[i].id);
          },
        ),
      ),
    );
  }

  void _showFilterPicker(
    BuildContext context,
    FilterOption option,
    DiscoveryCubit cubit,
  ) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        shrinkWrap: true,
        itemCount: option.choices.length,
        itemBuilder: (ctx, i) => ListTile(
          title: Text(option.choices[i].label),
          onTap: () {
            Navigator.pop(ctx);
            cubit.changeFilter(option.name, option.choices[i].value);
          },
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    return BlocBuilder<DiscoveryCubit, DiscoveryState>(
      builder: (context, state) {
        if (state.status == DiscoveryStatus.loading && state.manga.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        if (state.status == DiscoveryStatus.error && state.manga.isEmpty) {
          final isCfError =
              state.errorMessage?.contains('CloudflareException') == true ||
              state.errorMessage?.contains('Cloudflare') == true;
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isCfError ? Icons.shield_outlined : Icons.error_outline,
                  size: 48,
                  color: isCfError ? Colors.orange : Colors.red,
                ),
                const SizedBox(height: 12),
                Text(
                  isCfError
                      ? '需要完成 Cloudflare 验证'
                      : (state.errorMessage ?? '加载失败'),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                if (isCfError)
                  FilledButton.icon(
                    onPressed: () async {
                      final verified = await showCloudflareDialog(
                        context,
                        sourceId: state.sourceId,
                        sourceName: GetIt.instance<SourceRegistry>()
                            .get(state.sourceId)
                            ?.name,
                      );
                      // Auto-retry after returning from verification WebView
                      if (verified && context.mounted) {
                        context.read<DiscoveryCubit>().loadDiscovery();
                      }
                    },
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('去验证'),
                  ),
                if (isCfError) const SizedBox(height: 8),
                ElevatedButton(
                  onPressed: () =>
                      context.read<DiscoveryCubit>().loadDiscovery(),
                  child: const Text('重试'),
                ),
              ],
            ),
          );
        }

        final columns = Responsive.gridColumns(context);
        // Keep aspect ratio similar to original maxCrossAxisExtent: 180, ratio: 0.55
        const childAspectRatio = 0.55;
        final isGrid = state.viewMode == DiscoveryViewMode.grid;

        return RefreshIndicator(
          onRefresh: () => context.read<DiscoveryCubit>().refresh(),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollEndNotification &&
                  notification.metrics.extentAfter < 200) {
                context.read<DiscoveryCubit>().loadMore();
              }
              return false;
            },
            child: isGrid
                ? GridView.builder(
                    padding: const EdgeInsets.all(8),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      childAspectRatio: childAspectRatio,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                    ),
                    itemCount: state.manga.length + (state.hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= state.manga.length) {
                        return const Center(
                          child: CircularProgressIndicator(strokeWidth: 2),
                        );
                      }
                      return MangaGridCard(manga: state.manga[index]);
                    },
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: state.manga.length + (state.hasMore ? 1 : 0),
                    separatorBuilder: (context, index) => Divider(
                      height: 1,
                      indent: 96 + 12 + 12,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    itemBuilder: (context, index) {
                      if (index >= state.manga.length) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        );
                      }
                      return MangaListItem(manga: state.manga[index]);
                    },
                  ),
          ),
        );
      },
    );
  }
}

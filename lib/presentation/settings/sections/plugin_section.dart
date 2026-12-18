import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/presentation/common/login_dialog.dart';
import '../bloc/settings_cubit.dart';
import '../bloc/settings_state.dart';
import 'section_widgets.dart';
import 'source_network_dialog.dart';

/// "插件管理" section (was `_SettingsView._buildPluginSection`).
class PluginSection extends StatelessWidget {
  const PluginSection({super.key, required this.state});

  final SettingsState state;

  List<String> _buildStatusBadges(SourceNetworkConfig config) {
    final badges = <String>[];
    switch (config.proxyMode) {
      case SourceProxyMode.followGlobal:
        break;
      case SourceProxyMode.direct:
        badges.add('直连');
      case SourceProxyMode.useGlobalProxy:
        badges.add('全局代理');
      case SourceProxyMode.customProxy:
        badges.add(
          config.customProxy.isNotEmpty
              ? '代理 ${config.customProxy}'
              : '自定义代理',
        );
    }
    if (config.customBaseUrl.trim().isNotEmpty) {
      badges.add('自定义域名');
    }
    return badges;
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SettingsCubit>();
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildSettingsSectionHeader('插件管理'),
        ...state.visiblePlugins.map((plugin) {
          final enabled = !state.disabledSources.contains(plugin.id);
          final netConfig = state.networkConfigFor(plugin.id);
          final badges = _buildStatusBadges(netConfig);
          return ListTile(
            title: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                Text(plugin.name),
                if (plugin.needsProxy)
                  const Icon(Icons.vpn_lock, color: Colors.blue, size: 16),
                if (plugin.isAdult)
                  const Icon(
                    Icons.eighteen_up_rating,
                    color: Colors.redAccent,
                    size: 16,
                  ),
                for (final badge in badges)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      badge,
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
            subtitle: Text(
              '${plugin.description ?? ''} • 评分: ${plugin.score.toStringAsFixed(1)}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.tune, size: 20),
                  tooltip: '网络与域名设置',
                  onPressed: () async {
                    final result = await showSourceNetworkDialog(
                      context,
                      plugin: plugin,
                      initialConfig: netConfig,
                      globalProxyAddress: state.proxyAddress,
                    );
                    if (result != null) {
                      await cubit.setSourceNetworkConfig(plugin.id, result);
                    }
                  },
                ),
                if (plugin.href != null)
                  TextButton.icon(
                    onPressed: () => _navigateToVerify(context, plugin.id),
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('验证'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                Switch(
                  value: enabled,
                  onChanged: (v) => cubit.toggleSource(plugin.id, v),
                ),
              ],
            ),
          );
        }),
        const Divider(),
      ],
    );
  }
}

void _navigateToVerify(BuildContext context, String sourceId) async {
  final registry = GetIt.instance<SourceRegistry>();
  final source = registry.get(sourceId);
  if (source != null && source.requiresLogin) {
    if (source.isAuthenticated && source.needsSessionRefresh) {
      // Already authenticated but the token is nearing expiry: proactively
      // refresh silently before showing the dialog below. A failed refresh
      // just falls through to the normal login flow, per design spec §3.3.
      await tryRefreshSession(source);
    }
    // Show login dialog for sources that need email/password
    if (context.mounted) showLoginDialog(context, source);
  } else {
    context.push(AppRoutes.webviewPath(sourceId));
  }
}

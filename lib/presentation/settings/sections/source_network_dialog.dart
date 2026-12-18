import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter/material.dart';

/// 打开单个数据源的「网络与域名设置」弹窗，返回保存/重置后的配置；取消时返回 `null`。
Future<SourceNetworkConfig?> showSourceNetworkDialog(
  BuildContext context, {
  required PluginInfo plugin,
  required SourceNetworkConfig initialConfig,
  required String globalProxyAddress,
}) {
  return showDialog<SourceNetworkConfig>(
    context: context,
    builder: (dialogContext) => SourceNetworkDialog(
      plugin: plugin,
      initialConfig: initialConfig,
      globalProxyAddress: globalProxyAddress,
    ),
  );
}

/// 单个数据源的网络代理策略与自定义主域名设置弹窗。
class SourceNetworkDialog extends StatefulWidget {
  const SourceNetworkDialog({
    super.key,
    required this.plugin,
    required this.initialConfig,
    required this.globalProxyAddress,
  });

  final PluginInfo plugin;
  final SourceNetworkConfig initialConfig;
  final String globalProxyAddress;

  @override
  State<SourceNetworkDialog> createState() => _SourceNetworkDialogState();
}

class _SourceNetworkDialogState extends State<SourceNetworkDialog> {
  late SourceProxyMode _proxyMode;
  late final TextEditingController _customProxyController;
  late final TextEditingController _customBaseUrlController;

  String? _proxyError;
  String? _baseUrlError;

  @override
  void initState() {
    super.initState();
    _proxyMode = widget.initialConfig.proxyMode;
    _customProxyController = TextEditingController(
      text: widget.initialConfig.customProxy,
    );
    _customBaseUrlController = TextEditingController(
      text: widget.initialConfig.customBaseUrl,
    );
  }

  @override
  void dispose() {
    _customProxyController.dispose();
    _customBaseUrlController.dispose();
    super.dispose();
  }

  bool _isValidProxyAddress(String normalized) {
    final uri = Uri.tryParse('http://$normalized');
    return uri != null &&
        uri.host.isNotEmpty &&
        uri.hasPort &&
        uri.port > 0 &&
        uri.port <= 65535 &&
        uri.path.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.userInfo.isEmpty;
  }

  void _handleSave() {
    String? proxyError;
    String? baseUrlError;

    final normalizedProxy =
        SourceNetworkConfig.normalizeProxyAddress(_customProxyController.text);
    if (_proxyMode == SourceProxyMode.customProxy) {
      if (normalizedProxy.isEmpty) {
        proxyError = '请输入自定义代理地址';
      } else if (!_isValidProxyAddress(normalizedProxy)) {
        proxyError = '代理地址格式无效，请使用 host:port（如 127.0.0.1:7890）';
      }
    }

    final rawBaseUrl = widget.plugin.supportsCustomBaseUrl
        ? _customBaseUrlController.text.trim()
        : '';
    if (rawBaseUrl.isNotEmpty &&
        !SourceNetworkConfig.isValidBaseUrl(rawBaseUrl)) {
      baseUrlError = 'URL 格式错误，请输入以 http:// 或 https:// 开头的域名';
    }

    if (proxyError != null || baseUrlError != null) {
      setState(() {
        _proxyError = proxyError;
        _baseUrlError = baseUrlError;
      });
      return;
    }

    final result = SourceNetworkConfig(
      proxyMode: _proxyMode,
      customProxy:
          _proxyMode == SourceProxyMode.customProxy ? normalizedProxy : '',
      customBaseUrl: SourceNetworkConfig.normalizeBaseUrl(rawBaseUrl),
    );
    Navigator.of(context).pop(result);
  }

  void _handleReset() {
    Navigator.of(context).pop(const SourceNetworkConfig());
  }

  @override
  Widget build(BuildContext context) {
    final plugin = widget.plugin;
    final theme = Theme.of(context);
    final globalAddr = widget.globalProxyAddress.trim();

    return AlertDialog(
      title: Text('${plugin.name} · 网络与域名设置'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (plugin.defaultBaseUrl != null) ...[
                Text(
                  '默认域名：${plugin.defaultBaseUrl}',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
              ],
              if (plugin.fallbackBaseUrls.isNotEmpty) ...[
                Text(
                  '备用域名：${plugin.fallbackBaseUrls.join('、')}',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
              ],
              Text(
                '代理策略',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              RadioGroup<SourceProxyMode>(
                groupValue: _proxyMode,
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _proxyMode = value;
                    _proxyError = null;
                  });
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const RadioListTile<SourceProxyMode>(
                      value: SourceProxyMode.followGlobal,
                      title: Text('跟随全局代理'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    const RadioListTile<SourceProxyMode>(
                      value: SourceProxyMode.direct,
                      title: Text('强制直连'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    RadioListTile<SourceProxyMode>(
                      value: SourceProxyMode.useGlobalProxy,
                      title: const Text('强制使用全局代理'),
                      subtitle: Text(
                        globalAddr.isEmpty ? '当前未设置全局代理地址' : '地址：$globalAddr',
                      ),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    const RadioListTile<SourceProxyMode>(
                      value: SourceProxyMode.customProxy,
                      title: Text('自定义代理'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
              if (_proxyMode == SourceProxyMode.customProxy) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _customProxyController,
                  decoration: InputDecoration(
                    labelText: '自定义代理地址',
                    hintText: '127.0.0.1:7890',
                    errorText: _proxyError,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) {
                    if (_proxyError != null) {
                      setState(() => _proxyError = null);
                    }
                  },
                ),
              ],
              const SizedBox(height: 16),
              if (plugin.supportsCustomBaseUrl) ...[
                Text(
                  '自定义主域名（可选）',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _customBaseUrlController,
                  decoration: InputDecoration(
                    hintText: plugin.defaultBaseUrl ?? 'https://example.com',
                    helperText: '留空使用内置默认域名；故障时自动回退备用域名',
                    errorText: _baseUrlError,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) {
                    if (_baseUrlError != null) {
                      setState(() => _baseUrlError = null);
                    }
                  },
                ),
              ] else ...[
                Text(
                  '该数据源采用多端点架构，不支持自定义单一主域名',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _handleReset,
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _handleSave,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

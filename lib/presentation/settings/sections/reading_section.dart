import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../data/local/settings_store.dart';
import '../bloc/settings_cubit.dart';
import '../bloc/settings_state.dart';
import 'section_widgets.dart';

/// "阅读设置" section (was `_SettingsView._buildReadingSection`).
class ReadingSection extends StatelessWidget {
  const ReadingSection({super.key, required this.state});

  final SettingsState state;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SettingsCubit>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildSettingsSectionHeader('阅读设置'),
        ListTile(
          title: const Text('默认布局'),
          subtitle: Text(
            state.layoutMode == LayoutMode.horizontal ? '横向翻页' : '纵向滚动',
          ),
          trailing: SegmentedButton<LayoutMode>(
            segments: const [
              ButtonSegment(
                value: LayoutMode.horizontal,
                label: Text('横向'),
                icon: Icon(Icons.swap_horiz, size: 16),
              ),
              ButtonSegment(
                value: LayoutMode.vertical,
                label: Text('纵向'),
                icon: Icon(Icons.swap_vert, size: 16),
              ),
            ],
            selected: {state.layoutMode},
            onSelectionChanged: (set) => cubit.setLayoutMode(set.first),
          ),
        ),
        ListTile(
          title: const Text('阅读方向'),
          subtitle: Text(
            state.readingDirection == ReadingDirection.ltr ? '从左到右' : '从右到左',
          ),
          trailing: SegmentedButton<ReadingDirection>(
            segments: const [
              ButtonSegment(
                value: ReadingDirection.ltr,
                label: Text('LTR'),
              ),
              ButtonSegment(
                value: ReadingDirection.rtl,
                label: Text('RTL'),
              ),
            ],
            selected: {state.readingDirection},
            onSelectionChanged: (set) =>
                cubit.setReadingDirection(set.first),
          ),
        ),
        ListTile(
          title: const Text('双页模式'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_dualPageModeDescription(state.settings.dualPageMode)),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<DualPageMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: DualPageMode.single,
                      label: Text('关闭'),
                    ),
                    ButtonSegment(
                      value: DualPageMode.auto,
                      label: Text('自动（宽屏）'),
                    ),
                    ButtonSegment(
                      value: DualPageMode.dual,
                      label: Text('强制开启'),
                    ),
                  ],
                  selected: {state.settings.dualPageMode},
                  onSelectionChanged: (set) =>
                      cubit.setDualPageMode(set.first),
                ),
              ),
            ],
          ),
        ),
        if (state.settings.dualPageMode != DualPageMode.single)
          SwitchListTile(
            title: const Text('首页封面单独显示'),
            subtitle: const Text('每章第 1 页独占一屏，从第 2 页起左右成对拼接'),
            value: state.settings.dualPageCoverAlone,
            onChanged: cubit.setDualPageCoverAlone,
          ),
        SwitchListTile(
          title: const Text('自动翻页'),
          subtitle: Text(
            state.autoPageTurn
                ? '每 ${state.autoPageTurnInterval} 秒翻一页'
                : '已关闭',
          ),
          value: state.autoPageTurn,
          onChanged: cubit.setAutoPageTurn,
        ),
        if (state.autoPageTurn)
          ListTile(
            title: const Text('翻页间隔'),
            subtitle: Slider(
              value: state.autoPageTurnInterval.toDouble(),
              min: 2,
              max: 15,
              divisions: 13,
              label: '${state.autoPageTurnInterval}s',
              onChanged: (v) => cubit.setAutoPageTurnInterval(v.round()),
            ),
          ),
        const Divider(),
      ],
    );
  }

  String _dualPageModeDescription(DualPageMode mode) {
    switch (mode) {
      case DualPageMode.single:
        return '已关闭（始终单页显示）';
      case DualPageMode.auto:
        return '宽屏横屏时自动并排显示两页';
      case DualPageMode.dual:
        return '横向翻页时强制并排显示两页';
    }
  }
}

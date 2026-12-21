import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:comic_reader/data/local/category_store.dart';
import '../bloc/home_cubit.dart';
import '../bloc/home_state.dart';

/// Category management dialog: add / rename / delete categories.
Future<void> showShelfCategoryManager(BuildContext context) async {
  final cubit = context.read<HomeCubit>();
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return AlertDialog(
        title: const Text('分类管理'),
        content: SizedBox(
          width: double.maxFinite,
          child: BlocBuilder<HomeCubit, HomeState>(
            bloc: cubit,
            builder: (context, s) {
              if (s.categories.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('暂无分类，点击下方按钮添加'),
                );
              }
              return ListView.builder(
                shrinkWrap: true,
                itemCount: s.categories.length,
                itemBuilder: (context, index) {
                  final category = s.categories[index];
                  return ListTile(
                    dense: true,
                    title: Text(category.name),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit, size: 20),
                          tooltip: '重命名',
                          onPressed: () =>
                              _promptRenameCategory(ctx, cubit, category),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete, size: 20),
                          tooltip: '删除',
                          onPressed: () => cubit.removeCategory(category.id),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _promptAddCategory(ctx, cubit),
            icon: const Icon(Icons.add),
            label: const Text('添加分类'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

Future<void> _promptAddCategory(BuildContext context, HomeCubit cubit) async {
  final controller = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('添加分类'),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: '分类名称'),
        onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
          child: const Text('确定'),
        ),
      ],
    ),
  );
  if (name != null && name.isNotEmpty) {
    cubit.addCategory(name);
  }
}

Future<void> _promptRenameCategory(
  BuildContext context,
  HomeCubit cubit,
  Category category,
) async {
  final controller = TextEditingController(text: category.name);
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('重命名分类'),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: '分类名称'),
        onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
          child: const Text('确定'),
        ),
      ],
    ),
  );
  if (name != null && name.isNotEmpty && name != category.name) {
    cubit.renameCategory(category.id, name);
  }
}

/// Multi-select dialog to assign the selected manga to categories.
Future<void> showSetMangaCategoriesDialog(
  BuildContext context,
  HomeState state,
) async {
  final cubit = context.read<HomeCubit>();
  if (state.categories.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('请先在“分类管理”中添加分类')));
    return;
  }
  final selected = <String>{};
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            title: Text('设置分类（${state.selectedKeys.length} 项）'),
            content: SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: state.categories.map((category) {
                  return CheckboxListTile(
                    dense: true,
                    title: Text(category.name),
                    value: selected.contains(category.id),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          selected.add(category.id);
                        } else {
                          selected.remove(category.id);
                        }
                      });
                    },
                  );
                }).toList(),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('确定'),
              ),
            ],
          );
        },
      );
    },
  );
  if (confirmed == true) {
    cubit.setCategoriesForSelected(selected.toList());
  }
}

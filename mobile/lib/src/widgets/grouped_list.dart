import 'package:flutter/material.dart';

/// 按需构建列表，仅首尾行有外圆角。
class GroupedList extends StatelessWidget {
  const GroupedList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    const edge = Radius.circular(16);
    return SliverList.builder(
      itemCount: itemCount,
      itemBuilder: (context, index) => Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.vertical(
          top: index == 0 ? edge : Radius.zero,
          bottom: index == itemCount - 1 ? edge : Radius.zero,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            if (index > 0) const Divider(height: 1, indent: 16, endIndent: 16),
            itemBuilder(context, index),
          ],
        ),
      ),
    );
  }
}

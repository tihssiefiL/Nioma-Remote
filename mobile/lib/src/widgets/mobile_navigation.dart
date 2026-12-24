import 'package:flutter/material.dart';

const _duration = Duration(milliseconds: 250);
const _tabs = [
  ('工作台', Icons.grid_view_outlined, Icons.grid_view_rounded),
  ('会话', Icons.chat_bubble_outline, Icons.chat_bubble_rounded),
  ('设置', Icons.settings_outlined, Icons.settings),
];

class MobileNavigation extends StatelessWidget {
  const MobileNavigation({
    super.key,
    required this.index,
    required this.pending,
    required this.onSelect,
  });
  final int index, pending;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _duration;
    return ColoredBox(
      color: scheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedAlign(
                  alignment: AlignmentDirectional(index - 1.0, 0),
                  duration: duration,
                  curve: Curves.easeInOutCubic,
                  child: FractionallySizedBox(
                    widthFactor: 1 / _tabs.length,
                    child: Center(
                      child: Transform.translate(
                        offset: const Offset(0, -10),
                        child: DecoratedBox(
                          key: const ValueKey('nav-pill'),
                          decoration: ShapeDecoration(
                            shape: const StadiumBorder(),
                            color: scheme.secondaryContainer,
                          ),
                          child: const SizedBox(width: 64, height: 32),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            NavigationBar(
              height: 76,
              backgroundColor: Colors.transparent,
              elevation: 0,
              animationDuration: duration,
              selectedIndex: index,
              onDestinationSelected: onSelect,
              destinations: [
                for (final (i, tab) in _tabs.indexed)
                  InkWell(
                    onTap: () => onSelect(i),
                    splashFactory: NoSplash.splashFactory,
                    highlightColor: Colors.transparent,
                    borderRadius: BorderRadius.circular(20),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: index == i ? 1.0 : 0.0),
                      duration: duration,
                      curve: Curves.easeInOut,
                      builder: (context, t, _) {
                        final color = Color.lerp(
                          scheme.onSurfaceVariant,
                          scheme.primary,
                          t,
                        )!;
                        final icon = Transform.scale(
                          scale: 1 + .1 * (1 - (2 * t - 1).abs()),
                          child: Icon(
                            t >= .5 ? tab.$3 : tab.$2,
                            color: Color.lerp(
                              scheme.onSurfaceVariant,
                              scheme.onSecondaryContainer,
                              t,
                            ),
                          ),
                        );
                        return Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            SizedBox(
                              height: 32,
                              child: Center(
                                child: i == 0
                                    ? Badge(
                                        isLabelVisible: pending > 0,
                                        label: Text('$pending'),
                                        child: icon,
                                      )
                                    : icon,
                              ),
                            ),
                            SizedBox(
                              height: 20,
                              child: Center(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    tab.$1,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium
                                        ?.copyWith(
                                          color: color,
                                          fontWeight: FontWeight.lerp(
                                            FontWeight.w400,
                                            FontWeight.w700,
                                            t,
                                          ),
                                        ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 每个标签只保留一棵子树，快速切换不会让同一滚动控制器挂载两次。
class TabTransition extends StatefulWidget {
  const TabTransition({super.key, required this.index, required this.builder});
  final int index;
  final IndexedWidgetBuilder builder;

  @override
  State<TabTransition> createState() => _TabTransitionState();
}

class _TabTransitionState extends State<TabTransition> {
  late final _visited = <int>{widget.index};
  int _direction = 1;

  @override
  void didUpdateWidget(TabTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index) {
      _direction = widget.index.compareTo(oldWidget.index);
      _visited.add(widget.index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (final i in _visited)
            TweenAnimationBuilder<double>(
              key: ValueKey(i),
              tween: Tween(
                begin: _visited.length == 1 ? 1.0 : 0.0,
                end: i == widget.index ? 1.0 : 0.0,
              ),
              duration: reduce
                  ? Duration.zero
                  : i == widget.index
                  ? _duration
                  : const Duration(milliseconds: 90),
              curve: Curves.easeOutCubic,
              child: TickerMode(
                enabled: i == widget.index,
                child: ExcludeFocus(
                  excluding: i != widget.index,
                  child: widget.builder(context, i),
                ),
              ),
              builder: (context, t, child) {
                final active = i == widget.index;
                final direction = active
                    ? _direction
                    : i.compareTo(widget.index);
                return Offstage(
                  offstage: !active && t == 0,
                  child: IgnorePointer(
                    ignoring: !active,
                    child: ExcludeSemantics(
                      excluding: !active,
                      child: Transform.translate(
                        offset: Offset(direction * 12 * (1 - t), 0),
                        child: Opacity(opacity: t, child: child),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

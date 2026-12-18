import 'package:flutter/material.dart';

abstract final class AppSpace {
  static const double xs = 4, sm = 8, md = 12, lg = 16, xl = 24, xxl = 32;
  static bool compact(BuildContext context, double width) =>
      width < 600 || MediaQuery.textScalerOf(context).scale(14) > 21;
}

/// Keeps actions together, mirrors with directionality, and permits long labels.
class AppActionGroup extends StatelessWidget {
  final List<Widget> children;
  final double breakpoint;
  const AppActionGroup({
    super.key,
    required this.children,
    this.breakpoint = 600,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (box.maxWidth < breakpoint ||
          MediaQuery.textScalerOf(context).scale(14) > 21) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: AppSpace.sm),
              children[i],
            ],
          ],
        );
      }
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          alignment: WrapAlignment.end,
          children: [
            for (final child in children)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth),
                child: child,
              ),
          ],
        ),
      );
    },
  );
}

class AppFieldPair extends StatelessWidget {
  final Widget first, second;
  final int firstFlex, secondFlex;
  const AppFieldPair({
    super.key,
    required this.first,
    required this.second,
    this.firstFlex = 1,
    this.secondFlex = 1,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => AppSpace.compact(context, box.maxWidth)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, const SizedBox(height: 16), second],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: firstFlex, child: first),
              const SizedBox(width: 16),
              Expanded(flex: secondFlex, child: second),
            ],
          ),
  );
}

/// A toolbar whose flexible columns become stacked groups on narrow surfaces.
class AppResponsiveRow extends StatelessWidget {
  final List<Widget> children;
  final MainAxisAlignment mainAxisAlignment;
  final double breakpoint;
  const AppResponsiveRow({
    super.key,
    required this.children,
    this.mainAxisAlignment = MainAxisAlignment.start,
    this.breakpoint = 600,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (box.maxWidth < breakpoint ||
          AppSpace.compact(context, box.maxWidth)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final child in children)
              if (child is SizedBox && child.width != null)
                const SizedBox(height: 12)
              else
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: child is Expanded ? child.child : child,
                ),
          ],
        );
      }
      return Row(
        mainAxisAlignment: mainAxisAlignment,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: children,
      );
    },
  );
}

class AppFormSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;
  final String? description;
  const AppFormSection({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.description,
  });
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) => DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Padding(
          padding: EdgeInsets.all(box.maxWidth < 600 ? 16 : 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      icon,
                      color: colors.onPrimaryContainer,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
              if (description != null) ...[
                const SizedBox(height: 16),
                Text(
                  description!,
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 24),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

/// Preserves a readable table width while allowing both scroll directions.
class AppTableViewport extends StatelessWidget {
  final Widget child;
  const AppTableViewport({super.key, required this.child});
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: child,
        ),
      ),
    ),
  );
}

/// Retains the desktop split pane; at large type or short heights the whole
/// pane scrolls so the payment footer can never consume the cart viewport.
class AppAdaptivePane extends StatelessWidget {
  final List<Widget> children;
  final CrossAxisAlignment crossAxisAlignment;
  const AppAdaptivePane({
    super.key,
    required this.children,
    this.crossAxisAlignment = CrossAxisAlignment.center,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (box.maxHeight < 680 ||
          MediaQuery.textScalerOf(context).scale(14) > 21) {
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: crossAxisAlignment,
            children: [
              for (final child in children)
                // Short windows scroll the filters away; the list itself
                // still gets (nearly) a full screen, not a 3-row strip.
                child is Expanded
                    ? SizedBox(
                        height: (box.maxHeight * .9).clamp(360.0, 900.0),
                        child: child.child,
                      )
                    : child,
            ],
          ),
        );
      }
      return Column(crossAxisAlignment: crossAxisAlignment, children: children);
    },
  );
}

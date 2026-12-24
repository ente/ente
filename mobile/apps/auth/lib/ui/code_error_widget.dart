import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/ui/tools/debug/raw_codes_viewer.dart';
import 'package:ente_auth/utils/email_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

class CodeErrorWidget extends StatelessWidget {
  const CodeErrorWidget({super.key, required this.errors});

  final List<Code> errors;

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final colors = context.componentColors;
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(Radii.lg);

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final isNarrow = availableWidth < 260;

        return Container(
          width: double.infinity,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: theme.cardColor,
            borderRadius: radius,
          ),
          foregroundDecoration: theme.brightness == Brightness.dark
              ? BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(color: colors.strokeFaint),
                )
              : null,
          child: Stack(
            children: [
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: isNarrow ? 12 : Spacing.xl,
                  vertical: Spacing.xl,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        HugeIcon(
                          icon: HugeIcons.strokeRoundedInformationCircle,
                          size: 18,
                          color: colors.warning,
                        ),
                        const SizedBox(width: Spacing.sm),
                        Flexible(
                          child: Text(
                            l10n.error,
                            style: TextStyles.large.copyWith(
                              color: colors.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Spacing.md),
                    Text(
                      l10n.somethingWentWrongParsingCode(x: errors.length),
                      style: TextStyles.body.copyWith(color: colors.textBase),
                    ),
                    const SizedBox(height: Spacing.md),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: Spacing.md,
                        runSpacing: Spacing.sm,
                        children: [
                          ButtonComponent(
                            label: l10n.viewRawCodes,
                            variant: ButtonComponentVariant.secondary,
                            size: ButtonComponentSize.small,
                            density: ButtonComponentDensity.compact,
                            shouldSurfaceExecutionStates: false,
                            onTap: () async {
                              await showDialog(
                                context: context,
                                builder: (BuildContext context) {
                                  return RawCodesViewer(errors);
                                },
                                barrierColor: Colors.black87,
                                barrierDismissible: false,
                              );
                            },
                          ),
                          ButtonComponent(
                            label: l10n.contactSupport,
                            variant: ButtonComponentVariant.secondary,
                            size: ButtonComponentSize.small,
                            density: ButtonComponentDensity.compact,
                            shouldSurfaceExecutionStates: false,
                            onTap: () async {
                              await sendEmail(context, to: "support@ente.com");
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SizedBox(
                  height: 5,
                  child: ColoredBox(color: colors.warning),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

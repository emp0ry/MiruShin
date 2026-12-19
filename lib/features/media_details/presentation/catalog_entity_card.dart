import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/poster_image.dart';
import '../../tracking/domain/anilist_connections.dart';

/// Directory results aren't titles. Their portraits have no playback,
/// tracking, title localization or library status actions.
class CatalogEntityCard extends StatelessWidget {
  const CatalogEntityCard(this.entity, {super.key});

  final CatalogEntity entity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final studio = entity.key.kind == EntityKind.studio;
    final icon = Icon(
      studio ? Icons.apartment_rounded : Icons.person_outline_rounded,
      color: theme.colorScheme.primary,
      size: studio ? 32 : 40,
    );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => context.push(AppRoutes.entityPath(entity.key)),
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Ink(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppThemeExtension.of(context).surfaceColor,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: entity.image.isNotEmpty
                      ? PosterImage(
                          imageUrl: entity.image,
                          errorWidget: (_, _, _) => Center(child: icon),
                        )
                      : Center(
                          child: studio
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    icon,
                                    const SizedBox(height: 8),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      child: Text(
                                        entity.name,
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style: theme.textTheme.titleSmall,
                                      ),
                                    ),
                                  ],
                                )
                              : icon,
                        ),
                ),
              ),
            ),
            if (!studio) ...[
              const SizedBox(height: 7),
              SizedBox(
                height: MediaQuery.textScalerOf(context).scale(14) * 2.65,
                child: Text(
                  entity.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 14,
                    height: 1.25,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

import 'package:jadavil/theme.dart';

/// Zoomable timeline. Placeholder until Phase 5 (relevance LOD, location
/// lanes); kept in the Shell's IndexedStack so the navigation shape is final.
class Timeline extends StatelessWidget {
  const Timeline({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.timeline, size: 40, color: AppColors.accent),
            SizedBox(height: 12),
            Text(
              'The timeline is on its way',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 16,
                color: AppColors.onSurface,
              ),
            ),
            SizedBox(height: 6),
            Text(
              'Zoom out to see the great events of history, zoom in to find '
              'the smaller stories, and filter by place.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.onSurfaceMuted),
            ),
          ],
        ),
      ),
    );
  }
}

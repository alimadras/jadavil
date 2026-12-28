import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:jadavil/theme.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: FutureBuilder<PackageInfo>(
        future: PackageInfo.fromPlatform(),
        builder: (context, snap) {
          final version = snap.hasData
              ? 'v${snap.data!.version} (${snap.data!.buildNumber})'
              : '';
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.08),
                          shape: BoxShape.circle,
                        ),
                        child: const Text(
                          'جداول',
                          style: TextStyle(
                            fontFamily: kScriptFont,
                            fontSize: 42,
                            color: AppColors.primary,
                            height: 1.0,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Jadavil',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: AppColors.onSurface,
                          letterSpacing: 0.4,
                        ),
                      ),
                      if (version.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(version,
                              style: const TextStyle(
                                  color: AppColors.onSurfaceMuted)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 32),
                const _Section(
                  title: 'Our mission',
                  body:
                      'Jadavil — tables of my story — keeps the days of '
                      'history in both the Hijri and Gregorian calendars, and '
                      'lets the people who care about them verify, translate '
                      'and remember them together.',
                ),
                const _Section(
                  title: 'Credits',
                  body:
                      'Amiri typeface © Khaled Hosny — licensed under the SIL '
                      'Open Font License 1.1. Hijri dates follow the Misri '
                      '(Fatimid) tabular calendar. Events drawn from Wikipedia '
                      'are used under CC BY-SA and credited on each card.',
                ),
                const _Section(
                  title: 'Contact',
                  body:
                      'For feedback, corrections, or partnership enquiries, '
                      'reach out via msbhorizons.com.',
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.primary,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            body,
            style: const TextStyle(
              fontSize: 14,
              height: 1.55,
              color: AppColors.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

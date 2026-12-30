import 'package:flutter/material.dart';

class OnboardingSlide {
  const OnboardingSlide({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;
}

/// Shared by first-launch onboarding and the `?` help sheet.
const List<OnboardingSlide> kOnboardingSlides = [
  OnboardingSlide(
    icon: Icons.today_outlined,
    title: 'Welcome to Jadavil',
    body:
        'Tables of my story. Every day brings cards of what happened on this '
        'date in history — with the date in both the Hijri and Gregorian '
        'calendars, where it happened, who was there, and the source.',
  ),
  OnboardingSlide(
    icon: Icons.fact_check_outlined,
    title: 'History you help keep honest',
    body:
        'Mark whether an event interests you, correct its title, date or '
        'place from a source, add the place when it is missing, translate it, '
        'link it to the rest of its story, or tell us you were there. When '
        'enough readers agree, the event changes.',
  ),
  OnboardingSlide(
    icon: Icons.timeline,
    title: 'Zoom through time',
    body:
        'The timeline shows the most important events from far away. Pinch '
        'in and the smaller stories appear. Filter by place to follow one '
        'region through the centuries.',
  ),
  OnboardingSlide(
    icon: Icons.emoji_events_outlined,
    title: 'Earn points',
    body:
        'Every contribution earns points according to the effort it takes, '
        'and supporting the app earns them too. The most active keepers of '
        'history appear on the leaderboard.',
  ),
];

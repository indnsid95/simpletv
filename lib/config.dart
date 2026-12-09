import 'package:flutter/material.dart';

/// Filled in automatically by the GitHub build (owner/repo).
const String kGithubRepo = String.fromEnvironment('GITHUB_REPO', defaultValue: '');

/// Build number, filled in automatically by the GitHub build.
const int kAppBuild = int.fromEnvironment('APP_BUILD', defaultValue: 0);

const String kAppName = 'SimpleTV';

/// The classic "set-top box" blue look, used on every screen.
class AppColors {
  static const bg = Color(0xFF0B2D63); // page background (middle of the gradient)
  static const bgDeep = Color(0xFF061C40); // gradient edges
  static const bgGlow = Color(0xFF1E5AA8); // gradient centre
  static const surface = Color(0xFF0F3570); // cards and panels
  static const surface2 = Color(0xFF1C478C); // rows
  static const border = Color(0xFF3E6DB0);
  static const text = Color(0xFFFFFFFF);
  static const muted = Color(0xFFB4C7E3);
  static const accent = Color(0xFF2F63B2); // buttons
  static const accentLight = Color(0xFF8FB6EE);
  static const selected = Color(0xFFFFFFFF); // highlighted row (white bar)
  static const selectedText = Color(0xFF0B2A5B);
  static const live = Color(0xFFD7263D);
  static const keyRed = Color(0xFFD7263D);
  static const keyGreen = Color(0xFF2E9E4F);
  static const keyYellow = Color(0xFFE8B100);
  static const keyBlue = Color(0xFF2F6FEB);
  static const gold = Color(0xFFF2C14E); // favorite stars
}

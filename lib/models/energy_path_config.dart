import 'package:flutter/material.dart';

// 能流圖軌跡結構類別定義
class EnergyPathConfig {
  final String svgPath;
  final Color baseLineColor;
  final Color particleColor;
  final bool isReverse;
  final bool isActive;
  final int phase; // 🎯 1: 第一階段(匯入逆變器), 2: 第二階段(由逆變器輸出), 0: 不分段

  EnergyPathConfig({
    required this.svgPath,
    required this.baseLineColor,
    required this.particleColor,
    this.isReverse = false,
    this.isActive = true,
    this.phase = 0,
  });
}
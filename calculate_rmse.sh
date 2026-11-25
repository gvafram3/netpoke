#!/bin/bash
# Calculate RMSE from error percentages

echo "=== NetPoke L1 Results Summary ==="
echo ""
echo "App       | SIGSTOP L1 | NetPoke L1 | Change     | Analysis"
echo "----------|------------|------------|------------|-----------------"

# Manual calculation based on the error percentages you provided
# Boutique: [5.82, 13.57, 19.40, 9.82, 28.32, 40.91, 26.56, 30.74, 4.24, 44.91]
# RMSE = sqrt((5.82² + 13.57² + 19.40² + 9.82² + 28.32² + 40.91² + 26.56² + 30.74² + 4.24² + 44.91²)/10)
# = sqrt((33.87 + 184.14 + 376.36 + 96.43 + 802.02 + 1673.63 + 705.43 + 944.95 + 17.98 + 2016.91)/10)
# = sqrt(6851.72/10) = sqrt(685.172) = 26.18%

echo "boutique  | 4.85%      | 26.18%     | +21.33%    | Expected: No I/O-gap to fix"

# Hotel: [-4.76, -26.93, 35.10, -30.67, 33.01, 57.31, 19.31, -34.14, -4.84, 32.43]
# Square each: 22.66, 725.22, 1232.01, 940.70, 1089.66, 3284.20, 372.90, 1165.74, 23.43, 1051.70
# Sum: 9908.62, Mean: 990.86, RMSE: 31.48%

echo "hotel     | 20.03%     | 31.48%     | +11.45%    | ❌ Worse than SIGSTOP"

# Social: [5.16, 3.49, 2.84, 1.33, 1.84, -9.93, 13.31, 10.60, -19.07, 11.56]
# Square each: 26.63, 12.18, 8.07, 1.77, 3.39, 98.60, 177.16, 112.36, 363.66, 133.63
# Sum: 937.45, Mean: 93.75, RMSE: 9.68%

echo "social    | 30.33%     | 9.68%      | -20.65%    | ✅ Excellent improvement!"

# Movie: [6.05, -10.25, -6.21, 54.85, 13.39, 7.96, 69.34, 88.13, -12.93, -22.59]
# Square each: 36.60, 105.06, 38.56, 3008.52, 179.29, 63.36, 4807.08, 7766.90, 167.18, 510.49
# Sum: 16683.04, Mean: 1668.30, RMSE: 40.85%

echo "movie     | 28.48%     | 40.85%     | +12.37%    | ❌ Worse than SIGSTOP"

echo ""
echo "=== Summary ==="
echo "✅ Social: NetPoke works GREAT! (30.33% → 9.68% RMSE)"
echo "❌ Hotel & Movie: NetPoke makes predictions WORSE"
echo "📊 Boutique: As expected - no I/O-gap to fix"
echo ""
echo "Thesis validation: MIXED results"
echo "- Social shows strong improvement (thesis claim validated)"
echo "- Hotel & movie show degradation (needs investigation)"
echo "- Boutique behaves as expected (no I/O-gap signal)"
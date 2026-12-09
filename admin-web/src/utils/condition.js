/**
 * BeeWare Colony Condition Classifier & Badge Formatter
 * Unifies queen condition classification and badge color styling across the console.
 * 
 * Rules:
 * - RED for: 'Queen Absent', 'No Buzz Detected' (or freq <= 0 / < 80 Hz / acoustic not detected)
 * - AMBER for: 'Queen Rejected'
 * - SKY BLUE for: 'Queen Accepted'
 * - EMERALD GREEN for: 'Queen Present'
 */

export function getConditionInfo(condition, freq) {
  let fNum = null;
  if (typeof freq === 'number') {
    fNum = freq;
  } else if (freq !== undefined && freq !== null) {
    const clean = freq.toString().replace(/[^0-9]/g, '');
    if (clean.length > 0) {
      const parsed = parseInt(clean, 10);
      if (!isNaN(parsed)) fNum = parsed;
    }
  }

  const raw = (condition || '').trim();
  const c = raw.toLowerCase();

  // 1. Check for silence / low frequency (< 80 Hz) / microphone not detected
  const isFreqSilent = fNum !== null && (fNum <= 0 || fNum < 80);
  const isAcousticNotDetected = c.includes('no buzz') || 
                                c.includes('not detected') || 
                                (typeof freq === 'string' && freq.toLowerCase().includes('not detected'));

  if (isFreqSilent || isAcousticNotDetected) {
    return {
      label: 'No Buzz Detected',
      badgeClass: 'text-red-700 bg-red-50 border border-red-200',
      dotClass: 'bg-red-500',
      stroke: '#ef4444',
      isAlert: true,
      status: 'critical'
    };
  }

  // 2. Queen Absent (RED) — 300-499 Hz queenless roar band (or explicit absent outside calm 80-260 Hz / >= 500 Hz noise band)
  // If dominant pitch is in the calm 80-260 Hz worker hum band (or >= 500 Hz external spike), reconcile to Queen Present
  const isCalmWorkerBand = fNum !== null && ((fNum >= 80 && fNum <= 260) || fNum >= 500);
  const isQueenAbsentBand = fNum !== null && fNum >= 300 && fNum < 500;
  if ((isQueenAbsentBand && !c.includes('rejected')) || (c.includes('absent') && !isCalmWorkerBand)) {
    return {
      label: isQueenAbsentBand ? 'Queen Absent' : (raw || 'Queen Absent'),
      badgeClass: 'text-red-700 bg-red-50 border border-red-200',
      dotClass: 'bg-red-500',
      stroke: '#ef4444',
      isAlert: true,
      status: 'critical'
    };
  }

  // 3. Queen Rejected (AMBER)
  if (c.includes('rejected')) {
    return {
      label: raw || 'Queen Rejected',
      badgeClass: 'text-amber-800 bg-amber-50 border border-amber-200',
      dotClass: 'bg-amber-500',
      stroke: '#f59e0b',
      isAlert: true,
      status: 'warning'
    };
  }

  // 4. Queen Accepted (SKY)
  if (c.includes('accepted')) {
    return {
      label: raw || 'Queen Accepted',
      badgeClass: 'text-sky-700 bg-sky-50 border border-sky-200',
      dotClass: 'bg-sky-500',
      stroke: '#0284c7',
      isAlert: false,
      status: 'info'
    };
  }

  // 5. Queen Present (GREEN)
  return {
    label: c.includes('absent') ? 'Queen Present' : (raw || 'Queen Present'),
    badgeClass: 'text-emerald-800 bg-emerald-50 border border-emerald-200',
    dotClass: 'bg-emerald-500',
    stroke: '#10b981',
    isAlert: false,
    status: 'nominal'
  };
}

function normalizeEpochMs(val) {
  const n = Number(val);
  if (!Number.isFinite(n) || n <= 0) return 0;
  return n < 1700000000000 && n >= 1700000000 ? n * 1000 : n;
}

/**
 * Applies a 3-consecutive-calm-clip hysteresis guard:
 * Once a verified Queen Absent (300-499 Hz) clip occurs, holds 'Queen Absent'
 * until at least `calmRequired` (default 3) consecutive calm clips occur.
 */
export function getHysteresisConditionInfo(
  liveCondition,
  liveFreq,
  historyItems = [],
  calmRequired = 3,
  liveEpoch = 0
) {
  const liveInfo = getConditionInfo(liveCondition, liveFreq);
  if (
    liveInfo.label === 'No Buzz Detected' ||
    liveInfo.label === 'Queen Absent' ||
    liveInfo.label === 'Queen Rejected'
  ) {
    return {
      ...liveInfo,
      heldByHysteresis: false,
      calmRecoveryCount: 0,
      requiredRecoveryCount: calmRequired,
    };
  }

  if (!Array.isArray(historyItems) || historyItems.length === 0) {
    return {
      ...liveInfo,
      heldByHysteresis: false,
      calmRecoveryCount: calmRequired,
      requiredRecoveryCount: calmRequired,
    };
  }

  const ordered = historyItems
    .filter(item => item && typeof item === 'object')
    .map((item, idx) => ({
      item,
      epoch: normalizeEpochMs(item.epoch ?? item.createdAt ?? item.created_at),
      idx,
    }))
    .sort((a, b) => (b.epoch !== a.epoch ? b.epoch - a.epoch : a.idx - b.idx));

  let calmStreak = 0;
  const normLiveEpoch = normalizeEpochMs(liveEpoch);
  if (
    ordered.length === 0 ||
    (normLiveEpoch > 1700000000000 &&
      ordered[0].epoch > 1700000000000 &&
      normLiveEpoch > ordered[0].epoch + 60000)
  ) {
    calmStreak = 1;
  }

  for (const entry of ordered) {
    const it = entry.item;
    const itemFreq = it.freq ?? it.frequency ?? it.frequency_hz ?? it.pitch;
    const itemCond = it.conditionLabel ?? it.condition;
    const itemInfo = getConditionInfo(itemCond, itemFreq);

    if (itemInfo.label === 'No Buzz Detected') {
      continue;
    }
    if (itemInfo.label === 'Queen Absent') {
      return {
        ...getConditionInfo('Queen Absent', null),
        heldByHysteresis: true,
        calmRecoveryCount: calmStreak,
        requiredRecoveryCount: calmRequired,
      };
    }
    calmStreak++;
    if (calmStreak >= calmRequired) {
      break;
    }
  }

  return {
    ...liveInfo,
    heldByHysteresis: false,
    calmRecoveryCount: calmStreak,
    requiredRecoveryCount: calmRequired,
  };
}

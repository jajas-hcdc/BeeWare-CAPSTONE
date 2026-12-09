import React, { useState, useEffect, useMemo } from 'react';
import { ref, get, onValue } from 'firebase/database';
import { collection, getDocs, onSnapshot } from 'firebase/firestore';
import { rtdb, db } from '../firebase';
import { useAuth } from '../context/AuthContext';
import {
  getConditionInfo,
  getHysteresisConditionInfo,
  buildTelemetryEventSummary,
} from '../utils/condition';
import { 
  FileSpreadsheet, 
  ShieldCheck, 
  Printer, 
  Download, 
  Check,
  Table2,
  X
} from 'lucide-react';

function normalizeEpochMs(raw) {
  if (raw === undefined || raw === null || raw === '') return 0;
  const num = Number(raw);
  if (!Number.isFinite(num) || num <= 0) return 0;
  if (num >= 1700000000 && num < 1700000000000) return Math.round(num * 1000);
  return Math.round(num);
}

function formatManilaDate(epochMs) {
  if (!epochMs) return '';
  return new Date(epochMs).toLocaleDateString('en-US', {
    timeZone: 'Asia/Manila',
    month: 'short',
    day: '2-digit',
    year: 'numeric',
  });
}

function formatManilaTime(epochMs) {
  if (!epochMs) return '';
  return new Date(epochMs).toLocaleTimeString('en-US', {
    timeZone: 'Asia/Manila',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    hour12: true,
  });
}

const REPORT_START_MONTH = '2026-08';

const MONTH_SHORT_TO_NUM = {
  jan: '01', feb: '02', mar: '03', apr: '04', may: '05', jun: '06',
  jul: '07', aug: '08', sep: '09', oct: '10', nov: '11', dec: '12',
};

const FULL_MONTH_NAMES = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

function getManilaMonthKey(epochMs, recordedDate = '') {
  if (epochMs > 0) {
    const parts = new Date(epochMs).toLocaleDateString('en-CA', {
      timeZone: 'Asia/Manila',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    });
    if (/^\d{4}-\d{2}/.test(parts)) return parts.slice(0, 7);
  }
  const m = (recordedDate || '').match(/([A-Za-z]{3})\s+\d{1,2},?\s+(\d{4})/);
  if (m) {
    const num = MONTH_SHORT_TO_NUM[m[1].toLowerCase()];
    if (num) return `${m[2]}-${num}`;
  }
  return '';
}

function formatMonthLabel(monthKey) {
  const [y, m] = monthKey.split('-');
  const idx = parseInt(m, 10) - 1;
  if (idx >= 0 && idx < 12) return `${FULL_MONTH_NAMES[idx]} ${y}`;
  return monthKey;
}

function parseNumeric(val) {
  if (val === undefined || val === null || val === '') return null;
  const num = Number(val);
  return Number.isFinite(num) ? num : null;
}

function classifyTelemetryCondition(item, freqNum) {
  const explicit = (item?.conditionLabel || item?.condition || '').toString().trim();
  if (explicit) {
    return getConditionInfo(explicit, freqNum).label;
  }
  if (freqNum === null || freqNum < 80) return 'No Buzz Detected';
  if (freqNum >= 300 && freqNum < 500) return 'Queen Absent';
  return 'Queen Present';
}

function escapeCsvCell(val) {
  if (val === undefined || val === null) return '""';
  return `"${String(val).replace(/"/g, '""')}"`;
}

export default function ExportView() {
  const { currentUser, userRole, isAdmin } = useAuth();
  const [downloading, setDownloading] = useState(false);
  const [statusMsg, setStatusMsg] = useState(null);
  const [hives, setHives] = useState([]);
  // 'ALL' or a specific beehive's deviceId (for Telemetry CSV export)
  const [selectedCsvHive, setSelectedCsvHive] = useState('BW-013230');
  // Specific beehive's deviceId (for Printable Audit Document)
  const [selectedAuditHive, setSelectedAuditHive] = useState('BW-013230');
  // 'ALL' or a specific beehive's deviceId (for Tabular Activity & Incident Report card)
  const [selectedReportHive, setSelectedReportHive] = useState('BW-013230');
  const [selectedReportMonth, setSelectedReportMonth] = useState('ALL');
  const [isReportModalOpen, setIsReportModalOpen] = useState(false);
  const [printMode, setPrintMode] = useState('audit'); // 'audit' | 'tabular'
  const [reportHistoryRecords, setReportHistoryRecords] = useState([]);
  const [liveTelemetry, setLiveTelemetry] = useState(null);
  const [historyCountMap, setHistoryCountMap] = useState({});
  const [auditHistoryStats, setAuditHistoryStats] = useState({ count: 0, minFreq: null, maxFreq: null });
  const [auditHistoryRecords, setAuditHistoryRecords] = useState([]);
  const [reportFilterMode, setReportFilterMode] = useState('all'); // 'all' | 'incidents'

  // 1. Subscribe to registered beehives in Firestore
  useEffect(() => {
    if (!isAdmin) return;
    const unsub = onSnapshot(collection(db, 'hives'), (snap) => {
      const list = snap.docs.map(d => ({ id: d.id, ...d.data() }));
      setHives(list);
    });
    return () => unsub();
  }, [isAdmin]);

  // Unified beehive options matching AudioVaultView & DashboardView
  const beehiveOptions = useMemo(() => {
    const map = new Map();
    hives.forEach(h => {
      const devId = (h.deviceId || h.id || '').trim();
      if (devId && !map.has(devId)) {
        map.set(devId, {
          id: h.id,
          deviceId: devId,
          name: h.name || (devId === 'BW-013230' ? 'Hive 1' : devId === 'BW-08266C' ? 'Hive 2' : `Hive (${devId})`),
          location: h.location || 'Honea Bee Farm, Toril, Davao City',
        });
      }
    });
    if (map.size === 0) {
      map.set('BW-013230', {
        id: 'BW-013230',
        deviceId: 'BW-013230',
        name: 'Hive 1',
        location: 'Honea Bee Farm, Toril, Davao City',
      });
    }
    return Array.from(map.values());
  }, [hives]);

  // Keep selected dropdown values valid when fleet updates
  useEffect(() => {
    if (beehiveOptions.length === 0) return;
    const validIds = beehiveOptions.map(h => h.deviceId);
    const defaultId = validIds.includes('BW-013230') ? 'BW-013230' : validIds[0];

    if (selectedCsvHive !== 'ALL' && !validIds.includes(selectedCsvHive)) {
      setSelectedCsvHive(defaultId);
    }
    if (!validIds.includes(selectedAuditHive)) {
      setSelectedAuditHive(defaultId);
    }
    if (selectedReportHive !== 'ALL' && !validIds.includes(selectedReportHive)) {
      setSelectedReportHive(defaultId);
    }
  }, [beehiveOptions, selectedCsvHive, selectedAuditHive, selectedReportHive]);

  // Subscribe to history counts for all registered beehives (for accurate count preview)
  useEffect(() => {
    if (!isAdmin || beehiveOptions.length === 0) return;
    const unsubs = beehiveOptions.map(hive => {
      const histRef = ref(rtdb, `telemetry_history/${hive.deviceId}`);
      return onValue(histRef, (snap) => {
        const count = snap.exists() ? Object.keys(snap.val() || {}).length : 0;
        setHistoryCountMap(prev => ({ ...prev, [hive.deviceId]: count }));
      });
    });
    return () => unsubs.forEach(u => u());
  }, [isAdmin, beehiveOptions]);

  // Subscribe to live telemetry & history summary for the Printable Audit Document beehive
  useEffect(() => {
    if (!isAdmin || !selectedAuditHive) return;
    const telRef = ref(rtdb, `telemetry/${selectedAuditHive}`);
    const unsubTel = onValue(telRef, (snap) => {
      setLiveTelemetry(snap.exists() ? snap.val() : null);
    });

    const histRef = ref(rtdb, `telemetry_history/${selectedAuditHive}`);
    const unsubHist = onValue(histRef, (snap) => {
      if (!snap.exists()) {
        setAuditHistoryStats({ count: 0, minFreq: null, maxFreq: null });
        setAuditHistoryRecords([]);
        return;
      }
      const data = snap.val() || {};
      const entries = Object.entries(data);
      const validFreqs = entries
        .map(([, item]) => parseNumeric(item?.frequency ?? item?.frequency_hz))
        .filter(f => f !== null && f > 0);
      setAuditHistoryStats({
        count: entries.length,
        minFreq: validFreqs.length > 0 ? Math.min(...validFreqs) : null,
        maxFreq: validFreqs.length > 0 ? Math.max(...validFreqs) : null,
      });

      const parsedRows = entries
        .filter(([, item]) => item && typeof item === 'object')
        .map(([k, item]) => {
          const epochMs = normalizeEpochMs(item.epoch ?? item.created_at ?? item.createdAt);
          const freqNum = parseNumeric(item.frequency ?? item.frequency_hz);
          const tempNum = parseNumeric(item.temperature);
          const humNum = parseNumeric(item.humidity);
          const recordedDate = (item.recorded_date && String(item.recorded_date).trim())
            ? String(item.recorded_date).trim()
            : (epochMs ? formatManilaDate(epochMs) : '');
          const timestamp = (item.timestamp && String(item.timestamp).trim())
            ? String(item.timestamp).trim()
            : ((item.recorded_time && String(item.recorded_time).trim())
                ? String(item.recorded_time).trim()
                : (epochMs ? formatManilaTime(epochMs) : k));
          const cond = classifyTelemetryCondition(item, freqNum);
          const eventMeta = buildTelemetryEventSummary({
            deviceId: (item.deviceId || item.device_id || selectedAuditHive).toString(),
            recordedDate,
            timestamp,
            temp: tempNum,
            hum: humNum,
            freq: freqNum,
            condition: cond,
          });
          return {
            key: k,
            epochMs,
            recordedDate,
            timestamp,
            temp: tempNum,
            hum: humNum,
            freq: freqNum,
            condition: eventMeta.label,
            badgeClass: eventMeta.condInfo.badgeClass,
            isNotableIncident: eventMeta.isNotableIncident,
            summary: eventMeta.summary,
          };
        })
        .sort((a, b) => b.epochMs - a.epochMs);

      setAuditHistoryRecords(parsedRows);
    });

    return () => {
      unsubTel();
      unsubHist();
    };
  }, [isAdmin, selectedAuditHive]);

  // Subscribe to history entries for the dedicated Tabular Activity & Incident Report card
  useEffect(() => {
    if (!isAdmin || !selectedReportHive || beehiveOptions.length === 0) return;

    const targetHives = selectedReportHive === 'ALL'
      ? beehiveOptions
      : beehiveOptions.filter(h => h.deviceId === selectedReportHive);

    const byDevice = {};
    const rebuild = () => {
      const merged = Object.values(byDevice).flat().sort((a, b) => b.epochMs - a.epochMs);
      setReportHistoryRecords(merged);
    };

    const unsubs = targetHives.map(hive => {
      const devId = hive.deviceId;
      const histRef = ref(rtdb, `telemetry_history/${devId}`);
      return onValue(histRef, (snap) => {
        if (!snap.exists()) {
          byDevice[devId] = [];
          rebuild();
          return;
        }
        const data = snap.val() || {};
        byDevice[devId] = Object.entries(data)
          .filter(([, item]) => item && typeof item === 'object')
          .map(([k, item]) => {
            const epochMs = normalizeEpochMs(item.epoch ?? item.created_at ?? item.createdAt);
            const freqNum = parseNumeric(item.frequency ?? item.frequency_hz);
            const tempNum = parseNumeric(item.temperature);
            const humNum = parseNumeric(item.humidity);
            const recordedDate = (item.recorded_date && String(item.recorded_date).trim())
              ? String(item.recorded_date).trim()
              : (epochMs ? formatManilaDate(epochMs) : '');
            const timestamp = (item.timestamp && String(item.timestamp).trim())
              ? String(item.timestamp).trim()
              : ((item.recorded_time && String(item.recorded_time).trim())
                  ? String(item.recorded_time).trim()
                  : (epochMs ? formatManilaTime(epochMs) : k));
            const cond = classifyTelemetryCondition(item, freqNum);
            const eventMeta = buildTelemetryEventSummary({
              hiveName: hive.name,
              deviceId: (item.deviceId || item.device_id || devId).toString(),
              recordedDate,
              timestamp,
              temp: tempNum,
              hum: humNum,
              freq: freqNum,
              condition: cond,
            });
            const monthKey = getManilaMonthKey(epochMs, recordedDate);
            return {
              key: `${devId}_${k}`,
              hiveName: hive.name,
              deviceId: devId,
              epochMs,
              monthKey,
              recordedDate,
              timestamp,
              temp: tempNum,
              hum: humNum,
              freq: freqNum,
              condition: eventMeta.label,
              badgeClass: eventMeta.condInfo.badgeClass,
              isNotableIncident: eventMeta.isNotableIncident,
              summary: eventMeta.summary,
            };
          })
          .filter(r => !r.monthKey || r.monthKey >= REPORT_START_MONTH);
        rebuild();
      });
    });

    return () => unsubs.forEach(u => u());
  }, [isAdmin, selectedReportHive, beehiveOptions]);

  const activeAuditHive = useMemo(() => {
    return beehiveOptions.find(h => h.deviceId === selectedAuditHive) || beehiveOptions[0];
  }, [beehiveOptions, selectedAuditHive]);

  const activeReportHiveObj = useMemo(() => {
    if (selectedReportHive === 'ALL') return null;
    return beehiveOptions.find(h => h.deviceId === selectedReportHive) || beehiveOptions[0];
  }, [beehiveOptions, selectedReportHive]);

  const reportMonthOptions = useMemo(() => {
    const nowMonth = getManilaMonthKey(Date.now()) || '2026-12';
    let maxMonth = nowMonth >= REPORT_START_MONTH ? nowMonth : REPORT_START_MONTH;
    for (const r of reportHistoryRecords) {
      if (r.monthKey && r.monthKey > maxMonth) maxMonth = r.monthKey;
    }

    const opts = [];
    let [y, m] = REPORT_START_MONTH.split('-').map(Number);
    const [endY, endM] = maxMonth.split('-').map(Number);
    while (y < endY || (y === endY && m <= endM)) {
      const key = `${y}-${String(m).padStart(2, '0')}`;
      const count = reportHistoryRecords.filter(r => r.monthKey === key).length;
      opts.push({ key, label: formatMonthLabel(key), count });
      m++;
      if (m > 12) {
        m = 1;
        y++;
      }
    }
    return opts;
  }, [reportHistoryRecords]);

  const monthFilteredReportRecords = useMemo(() => {
    if (selectedReportMonth === 'ALL') return reportHistoryRecords;
    return reportHistoryRecords.filter(r => r.monthKey === selectedReportMonth);
  }, [reportHistoryRecords, selectedReportMonth]);

  const selectedReportRecordCount = useMemo(() => {
    return monthFilteredReportRecords.length;
  }, [monthFilteredReportRecords]);

  const activeCsvHiveObj = useMemo(() => {
    if (selectedCsvHive === 'ALL') return null;
    return beehiveOptions.find(h => h.deviceId === selectedCsvHive) || beehiveOptions[0];
  }, [beehiveOptions, selectedCsvHive]);

  const selectedCsvRecordCount = useMemo(() => {
    if (selectedCsvHive === 'ALL') {
      return beehiveOptions.reduce((sum, h) => sum + (historyCountMap[h.deviceId] || 0), 0);
    }
    return historyCountMap[selectedCsvHive] || 0;
  }, [beehiveOptions, historyCountMap, selectedCsvHive]);

  if (!isAdmin) {
    return (
      <div className="p-8 max-w-xl mx-auto my-12 text-center bg-white border border-slate-200 rounded-xl shadow-2xs">
        <h2 className="text-base font-bold text-slate-900 tracking-tight mb-2">Access Restricted</h2>
        <p className="text-xs text-slate-500 mb-4">
          Telemetry datasets and audit reporting are restricted to Apiary Administrators and Owners.
        </p>
        <span className="inline-block text-[11px] font-mono font-semibold text-slate-600 bg-slate-100 border border-slate-200 px-2.5 py-1 rounded">
          ROLE REQUIRED: ADMIN OR OWNER
        </span>
      </div>
    );
  }

  const downloadCsv = (filename, csvContent) => {
    const blob = new Blob([csvContent], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.setAttribute('href', url);
    link.setAttribute('download', filename);
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    URL.revokeObjectURL(url);
  };

  const handleExportTelemetryCsv = async () => {
    if (!isAdmin) return;
    setDownloading(true);
    const targetHives = selectedCsvHive === 'ALL'
      ? beehiveOptions
      : beehiveOptions.filter(h => h.deviceId === selectedCsvHive);

    const targetLabel = selectedCsvHive === 'ALL'
      ? `all ${targetHives.length} registered beehives`
      : `${activeCsvHiveObj?.name || selectedCsvHive} (${selectedCsvHive})`;

    setStatusMsg(`Querying verified telemetry records for ${targetLabel}...`);
    try {
      const header = [
        'Hive Name',
        'Device ID',
        'Recorded Date',
        'Timestamp',
        'Epoch (ms)',
        'Temperature (C)',
        'Humidity (%)',
        'Frequency (Hz)',
        'Queen Condition',
        'Event Summary',
        'Battery (%)',
        'Power Source',
        'WiFi RSSI (dBm)',
        'Record Key',
      ];

      const allSortedRecords = [];

      for (const hive of targetHives) {
        const devId = hive.deviceId;
        const [histSnap, liveSnap] = await Promise.all([
          get(ref(rtdb, `telemetry_history/${devId}`)),
          get(ref(rtdb, `telemetry/${devId}`)),
        ]);

        const recordMap = new Map();

        const ingestRecord = (key, item) => {
          if (!item || typeof item !== 'object') return;
          const epochMs = normalizeEpochMs(item.epoch ?? item.created_at ?? item.createdAt);
          const freqNum = parseNumeric(item.frequency ?? item.frequency_hz);
          const tempNum = parseNumeric(item.temperature);
          const humNum = parseNumeric(item.humidity);
          const battNum = parseNumeric(item.battery_level);
          const rssiNum = parseNumeric(item.wifi_rssi);

          const recordedDate = (item.recorded_date && String(item.recorded_date).trim())
            ? String(item.recorded_date).trim()
            : (epochMs ? formatManilaDate(epochMs) : '');
          const timestamp = (item.timestamp && String(item.timestamp).trim())
            ? String(item.timestamp).trim()
            : ((item.recorded_time && String(item.recorded_time).trim())
                ? String(item.recorded_time).trim()
                : (epochMs ? formatManilaTime(epochMs) : key));

          const condition = classifyTelemetryCondition(item, freqNum);
          const dedupeKey = epochMs > 0 ? `ep_${epochMs}` : `key_${key}`;

          const eventSummary = buildTelemetryEventSummary({
            hiveName: hive.name,
            deviceId: (item.deviceId || item.device_id || devId).toString(),
            recordedDate: recordedDate || '',
            timestamp: timestamp || '',
            temp: tempNum,
            hum: humNum,
            freq: freqNum,
            condition,
          }).summary;

          const existing = recordMap.get(dedupeKey);
          const merged = {
            sortEpoch: epochMs,
            hiveName: hive.name,
            deviceId: (item.deviceId || item.device_id || devId).toString(),
            recordedDate: recordedDate || existing?.recordedDate || '',
            timestamp: timestamp || existing?.timestamp || '',
            epochMs: epochMs || existing?.epochMs || '',
            temperature: tempNum !== null ? tempNum : (existing?.temperature ?? ''),
            humidity: humNum !== null ? humNum : (existing?.humidity ?? ''),
            frequency: freqNum !== null ? freqNum : (existing?.frequency ?? ''),
            condition: (item.conditionLabel || item.condition) ? condition : (existing?.condition || condition),
            eventSummary: eventSummary || existing?.eventSummary || '',
            battery: battNum !== null ? battNum : (existing?.battery ?? ''),
            powerSource: item.power_source || existing?.powerSource || '',
            wifiRssi: rssiNum !== null ? rssiNum : (existing?.wifiRssi ?? ''),
            recordKey: existing?.recordKey || key,
          };
          recordMap.set(dedupeKey, merged);
        };

        if (histSnap.exists()) {
          const data = histSnap.val() || {};
          Object.keys(data).forEach(k => ingestRecord(k, data[k]));
        }
        if (liveSnap.exists()) {
          ingestRecord('live_telemetry', liveSnap.val());
        }

        const hiveSorted = Array.from(recordMap.values()).sort((a, b) => {
          if (a.sortEpoch !== b.sortEpoch) return a.sortEpoch - b.sortEpoch;
          return String(a.recordKey).localeCompare(String(b.recordKey));
        });
        allSortedRecords.push(...hiveSorted);
      }

      const rows = [
        header,
        ...allSortedRecords.map(r => [
          r.hiveName,
          r.deviceId,
          r.recordedDate,
          r.timestamp,
          r.epochMs,
          r.temperature,
          r.humidity,
          r.frequency,
          r.condition,
          r.eventSummary,
          r.battery,
          r.powerSource,
          r.wifiRssi,
          r.recordKey,
        ]),
      ];

      const csvContent = rows.map(row => row.map(escapeCsvCell).join(',')).join('\n');
      const todayStr = new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });
      const fileSlug = selectedCsvHive === 'ALL' ? 'ALL_HIVES' : selectedCsvHive;
      downloadCsv(`beeware_telemetry_${fileSlug}_${todayStr}.csv`, csvContent);
      setStatusMsg(`Exported ${allSortedRecords.length} verified telemetry records for ${targetLabel}.`);
    } catch (e) {
      alert(`Export error: ${e.message}`);
    } finally {
      setDownloading(false);
      setTimeout(() => setStatusMsg(null), 5000);
    }
  };

  const handleExportUsersCsv = async () => {
    if (!isAdmin) return;
    setDownloading(true);
    setStatusMsg("Querying user roster...");
    try {
      const snap = await getDocs(collection(db, 'users'));
      let rows = [
        ['User ID', 'Display Name', 'Email Address', 'Role Classification', 'Status', 'Created At']
      ];

      snap.docs.forEach(docSnap => {
        const u = docSnap.data();
        let createdAtStr = '';
        if (u.createdAt?.toDate) {
          createdAtStr = u.createdAt.toDate().toLocaleString('en-US', { timeZone: 'Asia/Manila' });
        } else if (u.createdAt) {
          createdAtStr = String(u.createdAt);
        }
        rows.push([
          docSnap.id,
          u.displayName || 'Beekeeper',
          u.email || '',
          (u.role || 'beekeeper').toUpperCase(),
          u.status || 'Active',
          createdAtStr,
        ]);
      });

      const csvContent = rows.map(row => row.map(escapeCsvCell).join(',')).join('\n');
      const todayStr = new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });
      downloadCsv(`beeware_user_roles_${todayStr}.csv`, csvContent);
      setStatusMsg(`Exported ${snap.docs.length} user records successfully.`);
    } catch (e) {
      alert(`Export error: ${e.message}`);
    } finally {
      setDownloading(false);
      setTimeout(() => setStatusMsg(null), 4000);
    }
  };

  // Live computed metrics for the Printable Audit Document
  const liveTemp = parseNumeric(liveTelemetry?.temperature);
  const liveHum = parseNumeric(liveTelemetry?.humidity);
  const liveFreq = parseNumeric(liveTelemetry?.frequency ?? liveTelemetry?.frequency_hz);
  const liveEpoch = normalizeEpochMs(liveTelemetry?.epoch ?? liveTelemetry?.created_at);
  const liveDateStr = liveTelemetry?.recorded_date || (liveEpoch ? formatManilaDate(liveEpoch) : 'N/A');
  const liveTimeStr = liveTelemetry?.timestamp || (liveEpoch ? formatManilaTime(liveEpoch) : 'N/A');
  const liveConditionInfo = getHysteresisConditionInfo(
    liveTelemetry?.conditionLabel || liveTelemetry?.condition,
    liveFreq,
    auditHistoryRecords,
    3,
    liveEpoch
  );

  const visibleReportRows = useMemo(() => {
    if (reportFilterMode === 'incidents') {
      return monthFilteredReportRecords.filter(r => r.isNotableIncident);
    }
    return monthFilteredReportRecords;
  }, [monthFilteredReportRecords, reportFilterMode]);

  const selectedReportMonthLabel = useMemo(() => {
    if (selectedReportMonth === 'ALL') {
      const endLabel = reportMonthOptions.length > 0
        ? reportMonthOptions[reportMonthOptions.length - 1].label
        : 'December 2026';
      return `All Months (Aug 2026 – ${endLabel})`;
    }
    return formatMonthLabel(selectedReportMonth);
  }, [selectedReportMonth, reportMonthOptions]);

  const handlePrintDocument = (mode) => {
    setPrintMode(mode);
    setTimeout(() => window.print(), 80);
  };

  const handleExportTabularReportCsv = () => {
    if (!isAdmin) return;
    const rows = [
      ['Hive Name', 'Device ID', 'Recorded Date', 'Timestamp', 'Temperature (C)', 'Humidity (%)', 'Pitch (Hz)', 'Status', 'Event Summary'],
      ...visibleReportRows.map(r => [
        r.hiveName,
        r.deviceId,
        r.recordedDate,
        r.timestamp,
        r.temp !== null ? r.temp.toFixed(1) : '',
        r.hum !== null ? r.hum.toFixed(1) : '',
        r.freq !== null ? r.freq : '',
        r.condition,
        r.summary,
      ]),
    ];
    const csvContent = rows.map(row => row.map(escapeCsvCell).join(',')).join('\n');
    const todayStr = new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Manila' });
    const slug = selectedReportHive === 'ALL' ? 'ALL_HIVES' : selectedReportHive;
    const monthSlug = selectedReportMonth === 'ALL' ? 'AUG_TO_PRESENT' : selectedReportMonth;
    downloadCsv(`beeware_incident_report_${slug}_${monthSlug}_${todayStr}.csv`, csvContent);
    setStatusMsg(`Exported ${visibleReportRows.length} tabular report entries (${selectedReportMonthLabel}).`);
    setTimeout(() => setStatusMsg(null), 4000);
  };
  const liveConfidence = parseNumeric(liveTelemetry?.confidence);
  const liveHealthScore = parseNumeric(liveTelemetry?.healthScore);
  const liveFirmware = liveTelemetry?.firmware_version || '2.0.11';
  const liveRssi = parseNumeric(liveTelemetry?.wifi_rssi);
  const livePower = liveTelemetry?.power_source || liveTelemetry?.battery_status || 'N/A';

  const tempAssessment = (() => {
    if (liveTemp === null || liveTemp <= 0) return { label: 'Sensor Not Detected', cls: 'text-red-700' };
    if (liveTemp <= 25.0) return { label: 'Brood Chilling Alert', cls: 'text-red-700' };
    if (liveTemp >= 38.0) return { label: 'Overheating Alert', cls: 'text-red-700' };
    if (liveTemp >= 32.0 && liveTemp <= 36.0) return { label: 'Optimal Brood Range', cls: 'text-emerald-800' };
    return { label: 'Acceptable (Ambient Influenced)', cls: 'text-amber-700' };
  })();

  const humAssessment = (() => {
    if (liveHum === null || liveHum <= 0) return { label: 'Sensor Not Detected', cls: 'text-red-700' };
    if (liveHum >= 85.0) return { label: 'High Humidity Alert', cls: 'text-red-700' };
    if (liveHum >= 50.0 && liveHum <= 75.0) return { label: 'Optimal Nest Moisture', cls: 'text-emerald-800' };
    if (liveHum > 75.0) return { label: 'Elevated Tropical Moisture', cls: 'text-amber-700' };
    return { label: 'Low Nest Moisture', cls: 'text-amber-700' };
  })();

  const freqAssessment = (() => {
    if (liveFreq === null || liveFreq < 80) return { label: 'No Buzz Detected (< 80 Hz)', cls: 'text-red-700' };
    if (liveFreq >= 300 && liveFreq < 500) return { label: 'Queenless Agitation Band', cls: 'text-red-700' };
    if (liveFreq >= 500) return { label: 'External High-Hz Spike Guarded', cls: 'text-amber-700' };
    return { label: 'Queenright Worker Hum', cls: 'text-emerald-800' };
  })();

  const diagnosticSummary = (() => {
    if (!liveTelemetry) {
      return `No live telemetry record is currently available in Firebase RTDB for ${activeAuditHive?.name || selectedAuditHive} (${selectedAuditHive}). Verify node power and Wi-Fi connectivity before printing an official audit.`;
    }
    if (liveConditionInfo.label === 'No Buzz Detected') {
      return `Latest reading (${liveDateStr} ${liveTimeStr}) recorded ${liveFreq ?? 0} Hz, below the 80 Hz bee acoustic threshold. Inspect the INMP441 microphone wiring and verify active colony movement inside the brood box.`;
    }
    if (liveConditionInfo.label === 'Queen Absent') {
      return `Latest reading (${liveDateStr} ${liveTimeStr}) recorded elevated fanning frequency (${liveFreq} Hz) in the 300–499 Hz queenless agitation band. Inspect brood frames promptly for queen presence or emergency queen cells.`;
    }
    return `Latest live reading (${liveDateStr} ${liveTimeStr}) recorded ${liveFreq} Hz dominant buzz frequency, ${liveTemp !== null ? `${liveTemp.toFixed(1)}°C` : 'N/A'} internal temperature, and ${liveHum !== null ? `${liveHum.toFixed(1)}%` : 'N/A'} relative humidity. Colony acoustics indicate ${liveConditionInfo.label}${liveHealthScore !== null ? ` (Health Score: ${liveHealthScore}%)` : ''}. Continue routine non-invasive monitoring.`;
  })();

  return (
    <div className="p-3 sm:p-5 md:p-6 max-w-7xl mx-auto space-y-5 sm:space-y-6 min-w-0">
      {/* ================= SCREEN-ONLY INTERFACE ================= */}
      <div className="print:hidden space-y-6">
        {/* Header */}
        <div className="pb-4 border-b border-slate-200/80">
          <h2 className="text-lg font-bold text-slate-900 tracking-tight">Data Management & Exports</h2>
          <p className="text-xs text-slate-500">Generate verified CSV research datasets and live printable audit summaries from Firebase</p>
        </div>

        {statusMsg && (
          <div className="p-3 rounded-lg bg-emerald-50 border border-emerald-200 text-emerald-800 text-xs font-medium flex items-center gap-2">
            <Check className="w-3.5 h-3.5 text-emerald-600" />
            <span>{statusMsg}</span>
          </div>
        )}

        {/* Export Cards */}
        <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-4 gap-5">
          {/* Telemetry Dataset */}
          <div className="bg-white p-5 rounded-xl border border-slate-200/90 shadow-2xs flex flex-col justify-between space-y-4">
            <div className="space-y-3">
              <div className="flex items-center justify-between">
                <span className="text-[11px] font-mono font-semibold text-amber-700 bg-amber-50 px-2 py-0.5 rounded border border-amber-200">
                  CSV DATASET
                </span>
                <FileSpreadsheet className="w-4 h-4 text-slate-400" />
              </div>
              <div>
                <h3 className="font-semibold text-slate-900 text-sm">Telemetry Time Series</h3>
                <p className="text-xs text-slate-500 leading-relaxed mt-1">
                  Export chronologically sorted temperature, humidity, buzz frequency, and queen states ({selectedCsvRecordCount} history records).
                </p>
              </div>
              <div className="space-y-1">
                <label htmlFor="csv-beehive-select" className="block text-[11px] font-semibold text-slate-600">
                  Select Beehive
                </label>
                <select
                  id="csv-beehive-select"
                  value={selectedCsvHive}
                  onChange={(e) => setSelectedCsvHive(e.target.value)}
                  className="w-full text-xs font-medium text-slate-800 bg-slate-50 border border-slate-200 rounded-lg px-2.5 py-2 focus:outline-none focus:ring-2 focus:ring-amber-500/30 focus:bg-white transition cursor-pointer"
                >
                  {beehiveOptions.map(hive => (
                    <option key={hive.deviceId} value={hive.deviceId}>
                      {hive.name} ({hive.deviceId})
                    </option>
                  ))}
                  {beehiveOptions.length > 1 && (
                    <option value="ALL">All Registered Beehives ({beehiveOptions.length})</option>
                  )}
                </select>
              </div>
            </div>

            <button
              onClick={handleExportTelemetryCsv}
              disabled={downloading}
              className="w-full py-2 bg-slate-900 hover:bg-slate-800 text-white rounded-lg text-xs font-medium transition flex items-center justify-center gap-1.5 shadow-2xs cursor-pointer disabled:opacity-60"
            >
              <Download className="w-3.5 h-3.5" />
              <span>Export Telemetry CSV</span>
            </button>
          </div>

          {/* User RBAC */}
          <div className="bg-white p-5 rounded-xl border border-slate-200/90 shadow-2xs flex flex-col justify-between space-y-4">
            <div className="space-y-2">
              <div className="flex items-center justify-between">
                <span className="text-[11px] font-mono font-semibold text-blue-700 bg-blue-50 px-2 py-0.5 rounded border border-blue-200">
                  RBAC LOG
                </span>
                <ShieldCheck className="w-4 h-4 text-slate-400" />
              </div>
              <h3 className="font-semibold text-slate-900 text-sm">User Directory & Roles</h3>
              <p className="text-xs text-slate-500 leading-relaxed">
                Export member credentials, Owner, Admin, and Beekeeper role assignments, and account creation dates.
              </p>
            </div>

            <button
              onClick={handleExportUsersCsv}
              disabled={downloading}
              className="w-full py-2 bg-white hover:bg-slate-50 text-slate-700 border border-slate-200 rounded-lg text-xs font-medium transition flex items-center justify-center gap-1.5 shadow-2xs cursor-pointer disabled:opacity-60"
            >
              <Download className="w-3.5 h-3.5" />
              <span>Export User Roster</span>
            </button>
          </div>

          {/* Audit Print */}
          <div className="bg-white p-5 rounded-xl border border-slate-200/90 shadow-2xs flex flex-col justify-between space-y-4">
            <div className="space-y-3">
              <div className="flex items-center justify-between">
                <span className="text-[11px] font-mono font-semibold text-slate-600 bg-slate-100 px-2 py-0.5 rounded border border-slate-200">
                  AUDIT REPORT
                </span>
                <Printer className="w-4 h-4 text-slate-400" />
              </div>
              <div>
                <h3 className="font-semibold text-slate-900 text-sm">Printable Audit Document</h3>
                <p className="text-xs text-slate-500 leading-relaxed mt-1">
                  Generate a live printout or PDF summary populated with current Firebase metrics (Last sync: {liveTimeStr}).
                </p>
              </div>
              <div className="space-y-1">
                <label htmlFor="audit-beehive-select" className="block text-[11px] font-semibold text-slate-600">
                  Select Beehive
                </label>
                <select
                  id="audit-beehive-select"
                  value={selectedAuditHive}
                  onChange={(e) => setSelectedAuditHive(e.target.value)}
                  className="w-full text-xs font-medium text-slate-800 bg-slate-50 border border-slate-200 rounded-lg px-2.5 py-2 focus:outline-none focus:ring-2 focus:ring-amber-500/30 focus:bg-white transition cursor-pointer"
                >
                  {beehiveOptions.map(hive => (
                    <option key={hive.deviceId} value={hive.deviceId}>
                      {hive.name} ({hive.deviceId})
                    </option>
                  ))}
                </select>
              </div>
            </div>

            <button
              onClick={() => handlePrintDocument('audit')}
              className="w-full py-2 bg-white hover:bg-slate-50 text-slate-700 border border-slate-200 rounded-lg text-xs font-medium transition flex items-center justify-center gap-1.5 shadow-2xs cursor-pointer"
            >
              <Printer className="w-3.5 h-3.5" />
              <span>Print / PDF Document</span>
            </button>
          </div>

          {/* Tabular Activity & Incident Report Card */}
          <div className="bg-white p-5 rounded-xl border border-slate-200/90 shadow-2xs flex flex-col justify-between space-y-4">
            <div className="space-y-3">
              <div className="flex items-center justify-between">
                <span className="text-[11px] font-mono font-semibold text-purple-700 bg-purple-50 px-2 py-0.5 rounded border border-purple-200">
                  TABULAR REPORT
                </span>
                <Table2 className="w-4 h-4 text-slate-400" />
              </div>
              <div>
                <h3 className="font-semibold text-slate-900 text-sm">Tabular Incident Report</h3>
                <p className="text-xs text-slate-500 leading-relaxed mt-1">
                  View, filter, or print timestamped incident summaries (e.g. Queen Absent detections) ({selectedReportRecordCount} records).
                </p>
              </div>
              <div className="space-y-1">
                <label htmlFor="tabular-report-beehive-select" className="block text-[11px] font-semibold text-slate-600">
                  Select Beehive
                </label>
                <select
                  id="tabular-report-beehive-select"
                  value={selectedReportHive}
                  onChange={(e) => setSelectedReportHive(e.target.value)}
                  className="w-full text-xs font-medium text-slate-800 bg-slate-50 border border-slate-200 rounded-lg px-2.5 py-2 focus:outline-none focus:ring-2 focus:ring-amber-500/30 focus:bg-white transition cursor-pointer"
                >
                  {beehiveOptions.map(hive => (
                    <option key={hive.deviceId} value={hive.deviceId}>
                      {hive.name} ({hive.deviceId})
                    </option>
                  ))}
                  {beehiveOptions.length > 1 && (
                    <option value="ALL">All Registered Beehives ({beehiveOptions.length})</option>
                  )}
                </select>
              </div>
              <div className="space-y-1">
                <label htmlFor="tabular-report-month-select" className="block text-[11px] font-semibold text-slate-600">
                  Select Month
                </label>
                <select
                  id="tabular-report-month-select"
                  value={selectedReportMonth}
                  onChange={(e) => setSelectedReportMonth(e.target.value)}
                  className="w-full text-xs font-medium text-slate-800 bg-slate-50 border border-slate-200 rounded-lg px-2.5 py-2 focus:outline-none focus:ring-2 focus:ring-amber-500/30 focus:bg-white transition cursor-pointer"
                >
                  <option value="ALL">All Months (Since Aug 2026)</option>
                  {reportMonthOptions.map(m => (
                    <option key={m.key} value={m.key}>
                      {m.label} ({m.count})
                    </option>
                  ))}
                </select>
              </div>
            </div>

            <button
              onClick={() => setIsReportModalOpen(true)}
              className="w-full py-2 bg-white hover:bg-slate-50 text-slate-700 border border-slate-200 rounded-lg text-xs font-medium transition flex items-center justify-center gap-1.5 shadow-2xs cursor-pointer"
            >
              <Table2 className="w-3.5 h-3.5" />
              <span>View / Print Report</span>
            </button>
          </div>
        </div>
      </div>

      {/* ================= TABULAR REPORT MODAL ================= */}
      {isReportModalOpen && (
        <div className="print:hidden fixed inset-0 z-50 bg-slate-900/50 backdrop-blur-[1px] flex items-center justify-center p-4">
          <div className="bg-white rounded-xl border border-slate-200 shadow-xl w-full max-w-5xl max-h-[88vh] flex flex-col overflow-hidden">
            <div className="px-5 py-3.5 border-b border-slate-200 bg-slate-50/80 flex flex-col sm:flex-row sm:items-center justify-between gap-3">
              <div className="flex items-center gap-2.5">
                <Table2 className="w-4 h-4 text-purple-600 shrink-0" />
                <div>
                  <h3 className="text-xs font-bold text-slate-900 uppercase tracking-wider">
                    Tabular Activity &amp; Incident Report •{' '}
                    {selectedReportHive === 'ALL'
                      ? `All Registered Beehives (${beehiveOptions.length})`
                      : `${activeReportHiveObj?.name || selectedReportHive} (${selectedReportHive})`}
                  </h3>
                  <p className="text-[11px] text-slate-500">
                    {selectedReportMonthLabel} • Timestamped detection summaries ({visibleReportRows.length} entries shown)
                  </p>
                </div>
              </div>

              <div className="flex items-center gap-2 flex-wrap">
                <select
                  aria-label="Filter report month"
                  value={selectedReportMonth}
                  onChange={(e) => setSelectedReportMonth(e.target.value)}
                  className="text-[11px] font-semibold text-slate-800 bg-white border border-slate-200 rounded-lg px-2.5 py-1.5 focus:outline-none focus:ring-2 focus:ring-amber-500/30 cursor-pointer"
                >
                  <option value="ALL">All Months (Since Aug 2026)</option>
                  {reportMonthOptions.map(m => (
                    <option key={m.key} value={m.key}>
                      {m.label} ({m.count})
                    </option>
                  ))}
                </select>

                <div className="inline-flex rounded-lg border border-slate-200 bg-white p-0.5 text-[11px]">
                  <button
                    type="button"
                    onClick={() => setReportFilterMode('all')}
                    className={`px-2.5 py-1 rounded-md font-semibold transition cursor-pointer ${
                      reportFilterMode === 'all'
                        ? 'bg-slate-900 text-white'
                        : 'text-slate-600 hover:text-slate-900'
                    }`}
                  >
                    All Readings ({monthFilteredReportRecords.length})
                  </button>
                  <button
                    type="button"
                    onClick={() => setReportFilterMode('incidents')}
                    className={`px-2.5 py-1 rounded-md font-semibold transition cursor-pointer ${
                      reportFilterMode === 'incidents'
                        ? 'bg-red-600 text-white'
                        : 'text-slate-600 hover:text-slate-900'
                    }`}
                  >
                    Alerts Only ({monthFilteredReportRecords.filter(r => r.isNotableIncident).length})
                  </button>
                </div>

                <button
                  type="button"
                  onClick={handleExportTabularReportCsv}
                  className="px-2.5 py-1.5 bg-slate-900 hover:bg-slate-800 text-white rounded-lg text-[11px] font-medium transition flex items-center gap-1.5 cursor-pointer"
                >
                  <Download className="w-3 h-3" />
                  <span>Export CSV</span>
                </button>

                <button
                  type="button"
                  onClick={() => handlePrintDocument('tabular')}
                  className="px-2.5 py-1.5 bg-white hover:bg-slate-50 text-slate-700 border border-slate-200 rounded-lg text-[11px] font-medium transition flex items-center gap-1.5 cursor-pointer"
                >
                  <Printer className="w-3 h-3" />
                  <span>Print / PDF</span>
                </button>

                <button
                  type="button"
                  onClick={() => setIsReportModalOpen(false)}
                  className="p-1.5 text-slate-400 hover:text-slate-700 rounded-lg hover:bg-slate-100 transition cursor-pointer"
                  title="Close"
                >
                  <X className="w-4 h-4" />
                </button>
              </div>
            </div>

            <div className="overflow-x-auto overflow-y-auto flex-1">
              <table className="w-full text-left text-xs min-w-[780px]">
                <thead className="bg-slate-50/95 border-b border-slate-200 text-slate-500 font-semibold uppercase tracking-wider text-[11px] sticky top-0 z-10">
                  <tr>
                    <th className="py-2.5 px-4">Date &amp; Time</th>
                    <th className="py-2.5 px-3">Temp</th>
                    <th className="py-2.5 px-3">Humidity</th>
                    <th className="py-2.5 px-3">Pitch</th>
                    <th className="py-2.5 px-3">Status</th>
                    <th className="py-2.5 px-4">Event Summary</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-slate-100 text-slate-700">
                  {visibleReportRows.length === 0 ? (
                    <tr>
                      <td colSpan="6" className="text-center py-10 text-slate-400">
                        No recorded entries match this filter.
                      </td>
                    </tr>
                  ) : (
                    visibleReportRows.slice(0, 100).map((row) => (
                      <tr key={`${row.key}_${row.epochMs}`} className="hover:bg-slate-50/70 transition">
                        <td className="py-2.5 px-4 font-mono text-[11px] text-slate-600 whitespace-nowrap">
                          {row.recordedDate ? `${row.recordedDate} · ` : ''}{row.timestamp}
                        </td>
                        <td className="py-2.5 px-3 font-mono whitespace-nowrap">
                          {row.temp !== null ? `${row.temp.toFixed(1)}°C` : '--'}
                        </td>
                        <td className="py-2.5 px-3 font-mono whitespace-nowrap">
                          {row.hum !== null ? `${row.hum.toFixed(1)}%` : '--'}
                        </td>
                        <td className="py-2.5 px-3 font-mono font-semibold text-purple-700 whitespace-nowrap">
                          {row.freq !== null ? `${row.freq} Hz` : '--'}
                        </td>
                        <td className="py-2.5 px-3 whitespace-nowrap">
                          <span className={`inline-block px-2 py-0.5 rounded text-[10px] font-semibold border ${row.badgeClass}`}>
                            {row.condition}
                          </span>
                        </td>
                        <td className="py-2.5 px-4 text-xs text-slate-700 leading-snug">
                          {row.summary}
                        </td>
                      </tr>
                    ))
                  )}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      )}

      {/* ================= PRINT-ONLY OFFICIAL INSPECTION / TABULAR REPORT SHEET ================= */}
      <div className="hidden print:block font-sans text-slate-900 p-8 space-y-6 max-w-4xl mx-auto bg-white">
        {printMode === 'tabular' ? (
          <>
            <div className="border-b-2 border-slate-900 pb-4 flex justify-between items-start">
              <div>
                <h1 className="text-xl font-black uppercase tracking-tight text-slate-900">
                  BeeWare Tabular Activity &amp; Incident Report
                </h1>
                <p className="text-xs text-slate-600 font-medium mt-1">
                  {selectedReportHive === 'ALL'
                    ? `All Registered Beehives (${beehiveOptions.length})`
                    : `${activeReportHiveObj?.name || selectedReportHive} (${selectedReportHive}) • ${activeReportHiveObj?.location || ''}`}
                </p>
              </div>
              <div className="text-right text-xs font-mono">
                <span className="font-bold text-slate-800">MONTH:</span> {selectedReportMonthLabel}<br />
                <span className="font-bold text-slate-800">FILTER:</span> {reportFilterMode === 'incidents' ? 'Alerts Only' : 'All Readings'}<br />
                <span className="text-slate-500">PRINTED: {new Date().toLocaleString('en-US', { timeZone: 'Asia/Manila' })}</span>
              </div>
            </div>

            <table className="w-full text-[11px] border border-slate-300 text-left">
              <thead className="bg-slate-100 border-b border-slate-300 font-semibold text-slate-800">
                <tr>
                  <th className="p-1.5 border-r border-slate-300">Date &amp; Time</th>
                  <th className="p-1.5 border-r border-slate-300">Temp</th>
                  <th className="p-1.5 border-r border-slate-300">RH</th>
                  <th className="p-1.5 border-r border-slate-300">Pitch</th>
                  <th className="p-1.5 border-r border-slate-300">Status</th>
                  <th className="p-1.5">Event Summary</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-200">
                {visibleReportRows.slice(0, 60).map((row) => (
                  <tr key={`print_tab_${row.key}_${row.epochMs}`}>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.recordedDate ? `${row.recordedDate} · ` : ''}{row.timestamp}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.temp !== null ? `${row.temp.toFixed(1)}°C` : '--'}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.hum !== null ? `${row.hum.toFixed(1)}%` : '--'}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.freq !== null ? `${row.freq} Hz` : '--'}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-semibold whitespace-nowrap">
                      {row.condition}
                    </td>
                    <td className="p-1.5">{row.summary}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </>
        ) : (
          <>
        {/* Document Header */}
        <div className="border-b-2 border-slate-900 pb-4 flex justify-between items-start">
          <div>
            <h1 className="text-xl font-black uppercase tracking-tight text-slate-900">
              BeeWare Apiary Intelligence & Telemetry Audit
            </h1>
            <p className="text-xs text-slate-600 font-medium mt-1">
              Automated Hive Biometrics & Queen Viability Compliance Record
            </p>
          </div>
          <div className="text-right text-xs font-mono">
            <span className="font-bold text-slate-800">DOCUMENT ID:</span> BW-AUD-{new Date().getFullYear()}-{selectedAuditHive}<br />
            <span className="text-slate-500">PRINTED: {new Date().toLocaleString('en-US', { timeZone: 'Asia/Manila' })}</span>
          </div>
        </div>

        {/* Station Metadata Box */}
        <div className="grid grid-cols-2 gap-4 text-xs bg-slate-50 p-4 rounded border border-slate-300">
          <div>
            <span className="font-bold text-slate-700 block">Beehive & Apiary Facility:</span>
            <span>{activeAuditHive?.name || 'Hive 1'} • {activeAuditHive?.location || 'Honea Bee Farm, Toril, Davao City'}</span>
          </div>
          <div>
            <span className="font-bold text-slate-700 block">Inspector / Auditor:</span>
            <span>{currentUser?.displayName || currentUser?.email || 'Apiary Lead'} ({userRole?.toUpperCase() || 'OWNER'})</span>
          </div>
          <div>
            <span className="font-bold text-slate-700 block">Primary Sensor Node:</span>
            <span>{selectedAuditHive} (ESP32 • INMP441 16 kHz I2S • DHT22 • v{liveFirmware})</span>
          </div>
          <div>
            <span className="font-bold text-slate-700 block">Latest Telemetry Sync:</span>
            <span>{liveDateStr} • {liveTimeStr} ({livePower}{liveRssi !== null ? ` • ${liveRssi} dBm` : ''})</span>
          </div>
        </div>

        {/* Biometrics Table */}
        <div>
          <h2 className="text-xs font-bold uppercase tracking-wider mb-2 text-slate-800">
            1. Live Hive Colony Biometric & Acoustic Telemetry Snapshot
          </h2>
          <div className="overflow-x-auto">
            <table className="w-full text-xs border border-slate-300 text-left min-w-[500px]">
              <thead className="bg-slate-100 border-b border-slate-300 font-semibold text-slate-800">
                <tr>
                  <th className="p-2 border-r border-slate-300">Metric Parameter</th>
                  <th className="p-2 border-r border-slate-300">Observed Live Value</th>
                  <th className="p-2 border-r border-slate-300">Reference Range</th>
                  <th className="p-2">Assessment</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-200">
                <tr>
                  <td className="p-2 border-r border-slate-300 font-medium">Brood Nest Temperature</td>
                  <td className="p-2 border-r border-slate-300 font-mono font-bold">
                    {liveTemp !== null ? `${liveTemp.toFixed(1)}°C` : 'N/A'}
                  </td>
                  <td className="p-2 border-r border-slate-300 font-mono">32.0°C – 36.0°C</td>
                  <td className={`p-2 font-bold ${tempAssessment.cls}`}>{tempAssessment.label}</td>
                </tr>
                <tr>
                  <td className="p-2 border-r border-slate-300 font-medium">Internal Relative Humidity</td>
                  <td className="p-2 border-r border-slate-300 font-mono font-bold">
                    {liveHum !== null ? `${liveHum.toFixed(1)}%` : 'N/A'}
                  </td>
                  <td className="p-2 border-r border-slate-300 font-mono">50.0% – 75.0% (Alert &ge; 85%)</td>
                  <td className={`p-2 font-bold ${humAssessment.cls}`}>{humAssessment.label}</td>
                </tr>
                <tr>
                  <td className="p-2 border-r border-slate-300 font-medium">Dominant Buzz Frequency</td>
                  <td className="p-2 border-r border-slate-300 font-mono font-bold">
                    {liveFreq !== null ? `${liveFreq} Hz` : 'N/A'}
                    {auditHistoryStats.minFreq !== null && auditHistoryStats.maxFreq !== null
                      ? ` (History: ${auditHistoryStats.minFreq}–${auditHistoryStats.maxFreq} Hz)`
                      : ''}
                  </td>
                  <td className="p-2 border-r border-slate-300 font-mono">80 Hz – 260 Hz</td>
                  <td className={`p-2 font-bold ${freqAssessment.cls}`}>{freqAssessment.label}</td>
                </tr>
                <tr>
                  <td className="p-2 border-r border-slate-300 font-medium">Queen Viability State</td>
                  <td className="p-2 border-r border-slate-300 font-bold">
                    {liveConditionInfo.label}
                    {liveConfidence !== null ? ` (${liveConfidence}% conf.)` : ''}
                  </td>
                  <td className="p-2 border-r border-slate-300 font-mono">CNN / Mel-Spectrogram + 2048-pt FFT</td>
                  <td className={`p-2 font-bold ${liveConditionInfo.isAlert ? 'text-red-700' : 'text-emerald-800'}`}>
                    {liveHealthScore !== null ? `Health Score: ${liveHealthScore}%` : liveConditionInfo.label}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        {/* Diagnostic Action Statement */}
        <div className="p-3.5 bg-slate-50 border border-slate-300 rounded text-xs space-y-1.5">
          <span className="font-bold block text-slate-800">2. Algorithmic Diagnostics & Action Assessment:</span>
          <p className="text-slate-700 leading-relaxed">
            {diagnosticSummary}
          </p>
        </div>

        {/* Chronological Tabular Incident Log */}
        {visibleReportRows.length > 0 && (
          <div>
            <h2 className="text-xs font-bold uppercase tracking-wider mb-2 text-slate-800">
              3. Tabular Telemetry &amp; Incident Report ({visibleReportRows.slice(0, 30).length} Recent Entries)
            </h2>
            <table className="w-full text-[11px] border border-slate-300 text-left">
              <thead className="bg-slate-100 border-b border-slate-300 font-semibold text-slate-800">
                <tr>
                  <th className="p-1.5 border-r border-slate-300">Date &amp; Time</th>
                  <th className="p-1.5 border-r border-slate-300">Temp</th>
                  <th className="p-1.5 border-r border-slate-300">RH</th>
                  <th className="p-1.5 border-r border-slate-300">Pitch</th>
                  <th className="p-1.5 border-r border-slate-300">Status</th>
                  <th className="p-1.5">Event Summary</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-200">
                {visibleReportRows.slice(0, 30).map((row) => (
                  <tr key={`print_${row.key}_${row.epochMs}`}>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.recordedDate ? `${row.recordedDate} · ` : ''}{row.timestamp}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.temp !== null ? `${row.temp.toFixed(1)}°C` : '--'}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.hum !== null ? `${row.hum.toFixed(1)}%` : '--'}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-mono whitespace-nowrap">
                      {row.freq !== null ? `${row.freq} Hz` : '--'}
                    </td>
                    <td className="p-1.5 border-r border-slate-300 font-semibold whitespace-nowrap">
                      {row.condition}
                    </td>
                    <td className="p-1.5">{row.summary}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

        {/* Sign-Off Block */}
        <div className="pt-8 grid grid-cols-2 gap-12 text-xs">
          <div className="border-t border-slate-400 pt-2">
            <span className="font-bold block">Inspected By:</span>
            <span className="text-slate-600 font-mono">{currentUser?.displayName || currentUser?.email || 'Authorized Apiary Officer'}</span>
            <span className="text-[10px] text-slate-400 block mt-0.5">Apiary Operations & Surveillance</span>
          </div>
          <div className="border-t border-slate-400 pt-2">
            <span className="font-bold block">Verified & Approved By:</span>
            <span className="text-slate-600 font-mono">Lead Research Investigator / Farm Owner</span>
            <span className="text-[10px] text-slate-400 block mt-0.5">Capstone Research & Defense Committee</span>
          </div>
        </div>
          </>
        )}
      </div>
    </div>
  );
}

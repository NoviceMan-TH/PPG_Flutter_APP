import sys, os, datetime
import numpy as np
import plotly.graph_objs as go
from plotly.subplots import make_subplots
from scipy.stats import skew

from PyQt5.QtWidgets import (
    QApplication, QMainWindow, QVBoxLayout, QWidget,
    QPushButton, QFileDialog, QCheckBox, QHBoxLayout, QLabel, QLineEdit, QMessageBox   # ★ NEW: QMessageBox
)
from PyQt5.QtWebEngineWidgets import QWebEngineView
from PyQt5.QtCore import QUrl, QObject, pyqtSlot
from PyQt5.QtWebChannel import QWebChannel
from PyQt5.QtGui import QDoubleValidator

# from scipy.ndimage import median_filter
from scipy.signal import cheby2, sosfiltfilt, find_peaks

# -------- utils --------
def zscore(x):
    x = np.asarray(x)
    std = np.std(x)
    return (x - np.mean(x)) / (std if std != 0 else 1.0)

def estimate_fs_from_times(times):
    if len(times) < 2:
        return 250.0
    dt = np.diff([t.timestamp() for t in times])
    dt = dt[(dt > 0) & (dt < np.percentile(dt, 95))]
    if len(dt) == 0:
        return 250.0
    fs = 1.0 / np.median(dt)
    return fs if (np.isfinite(fs) and 10 <= fs <= 1000) else 250.0

def parse_ppg_txt_file(filename):
    times, values = [], []
    with open(filename, 'r', encoding='utf-8-sig') as f:
        lines = f.readlines()
    data_started = False
    for line in lines:
        if 'time' in line.lower() and 'value' in line.lower():
            data_started = True
            continue
        if data_started:
            try:
                t_str, v_str = line.strip().split(',')
                v = float(v_str.strip())
                try:
                    t = datetime.datetime.fromisoformat(t_str.strip())
                except:
                    t = datetime.datetime.strptime(t_str.strip(), "%H:%M:%S.%f")
                    t = datetime.datetime.combine(datetime.date.today(), t.time())
                times.append(t); values.append(v)
            except:
                continue
    return times, values

def cheby2_bandpass_sos(signal, fs, lowcut=0.3, highcut=8.0, order=4, rs=30):
    nyq = 0.5*fs
    low, high = lowcut/nyq, highcut/nyq
    if not (0 < low < high < 1):
        raise ValueError(f"Invalid band {lowcut}-{highcut} Hz for fs={fs} Hz")
    sos = cheby2(order, rs, [low, high], btype='bandpass', output='sos')
    return sosfiltfilt(sos, signal)

def compute_fft(y, fs):
    N = len(y)
    if N == 0: return np.array([]), np.array([])
    Y = np.fft.rfft(y)
    freqs = np.fft.rfftfreq(N, d=1.0/fs)
    mag = np.abs(Y)*2.0/N
    return freqs, mag

def detect_valleys(filtered_sig, fs, max_bpm=180, prominence_scale=0.6):
    min_interval_sec = 60.0 / max_bpm
    distance = max(int(min_interval_sec * fs), 1)
    prom = np.std(filtered_sig) * prominence_scale
    idx, _ = find_peaks(-filtered_sig, distance=distance, prominence=prom)
    return idx

def moving_avg(x, win):
    if win <= 1: return x
    win = int(win)
    if win >= len(x): return x
    c = np.convolve(x, np.ones(win)/win, mode='same')
    return c

def decimate_for_display(x, y, max_points=8000):
    n = len(x)
    if n <= max_points:
        return x, y
    step = int(np.ceil(n / max_points))
    return x[::step], y[::step]

def compute_sqi(signal, min_len=40):
    if len(signal) < min_len:
        return 0.0
    s = skew(signal)
    if s == 0:
        return 1.0
    return 1.0 / (1.0 + np.abs(s))



# --- AUT 겹치기 평균(고정 창) ---
def compute_aut_stacked(raw, fil, fs, win_sec=2.0, stride_sec=1.0, sqi_thr=0.7):
    L = max(int(win_sec * fs), 1)
    step = max(int(stride_sec * fs), 1)
    segs_r, segs_f = [], []
    for s in range(0, len(raw) - L + 1, step):
        e = s + L
        seg_r = raw[s:e]; seg_f = fil[s:e]
        if compute_sqi(seg_r) >= sqi_thr and compute_sqi(seg_f) >= sqi_thr:
            segs_r.append(seg_r - np.mean(seg_r))
            segs_f.append(seg_f - np.mean(seg_f))
    if not segs_r:
        return np.array([]), np.array([]), np.array([])
    M_r = np.vstack(segs_r)
    M_f = np.vstack(segs_f)
    mean_r = np.mean(M_r, axis=0)
    mean_f = np.mean(M_f, axis=0)
    wtime = np.arange(M_r.shape[1]) / fs
    return wtime, mean_r, mean_f

# --- NEW: valley↔valley 한 파형을 겹쳐 평균 + 개수 반환 ---
def compute_aut_stacked_beats(raw, fil, filtered_for_valleys, valley_idx,
                              sqi_thr=0.7, target_len=200):
    """
    연속 valley 사이 구간(한 비트)을 DC제거 후 동일 길이로 리샘플하여 평균.
    반환: phase(0..1), mean_raw, mean_fil, n_good_beats
    """
    if valley_idx is None or len(valley_idx) < 2:
        return np.array([]), np.array([]), np.array([]), 0

    beats_r, beats_f = [], []

    def resample_to(y, Lout):
        if len(y) < 2:
            return None
        x_old = np.linspace(0, 1, num=len(y))
        x_new = np.linspace(0, 1, num=Lout)
        return np.interp(x_new, x_old, y)

    for i in range(len(valley_idx) - 1):
        s = int(valley_idx[i]); e = int(valley_idx[i+1])
        if e - s < 5:
            continue
        seg_r = raw[s:e]
        seg_f = fil[s:e]
        if compute_sqi(seg_r) < sqi_thr or compute_sqi(seg_f) < sqi_thr:
            continue
        seg_r = seg_r - np.mean(seg_r)
        seg_f = seg_f - np.mean(seg_f)
        r_rs = resample_to(seg_r, target_len)
        f_rs = resample_to(seg_f, target_len)
        if r_rs is None or f_rs is None:
            continue
        beats_r.append(r_rs)
        beats_f.append(f_rs)

    if not beats_r:
        return np.array([]), np.array([]), np.array([]), 0

    M_r = np.vstack(beats_r)
    M_f = np.vstack(beats_f)
    mean_r = np.mean(M_r, axis=0)
    mean_f = np.mean(M_f, axis=0)
    phase = np.linspace(0.0, 1.0, target_len)
    n_good = M_r.shape[0]
    return phase, mean_r, mean_f, n_good

# -------- GUI & Qt-Plotly Bridge --------
class PlotBridge(QObject):
    def __init__(self, parent=None):
        super().__init__(parent)
        self.main_window = parent

    @pyqtSlot(float, float)
    def on_relayout(self, xmin, xmax):
        self.main_window.update_plot(xmin, xmax)

class PlotWindow(QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("PPG Viewer — Multi-panel (SQI, Filtering, Overlay, FFT)")
        self.setGeometry(100, 100, 1280, 1120)

        self.view = QWebEngineView()
        self.bridge = PlotBridge(self)

        channel = QWebChannel(self.view.page())
        channel.registerObject("bridge", self.bridge)
        self.view.page().setWebChannel(channel)

        self.btn_load = QPushButton("📂 텍스트 파일 선택하여 그래프 보기")
        self.btn_load.clicked.connect(self.load_and_plot)
        self.btn_reset = QPushButton("전체 데이터 보기 (리셋)")
        self.btn_reset.clicked.connect(lambda: self.update_plot(None, None))

        # ★ NEW: beat-wise AUT 저장 버튼
        self.btn_export_bt = QPushButton("AUT(beat) TXT로 저장")      # ★ NEW
        self.btn_export_bt.clicked.connect(self.export_aut_beats)      # ★ NEW

        self.chk_zscore = QCheckBox("z-score 정규화")
        # self.chk_median = QCheckBox("Median(size=5)")
        self.chk_align  = QCheckBox("Overlay: Filtered를 Raw 기준선에 맞추기")

        # AUT 옵션
        #self.chk_aut_tl = QCheckBox("AUT(타임라인)")
        self.chk_aut_st = QCheckBox("AUT(고정창 겹치기 평균)")
        self.chk_aut_bt = QCheckBox("AUT(한파형: valley↔valley)")

        self.chk_zscore.setChecked(False)
        # self.chk_median.setChecked(False)
        self.chk_align.setChecked(False)
        #self.chk_aut_tl.setChecked(False)
        self.chk_aut_st.setChecked(True)
        self.chk_aut_bt.setChecked(True)

        # 윈도우 시간 입력
        self.txt_aut_win = QLineEdit()
        self.txt_aut_win.setPlaceholderText("윈도우(s)")
        self.txt_aut_win.setText("2.0")
        self.txt_aut_win.setFixedWidth(70)
        self.txt_aut_win.setValidator(QDoubleValidator(0.05, 30.0, 2))
        self.txt_aut_win.editingFinished.connect(lambda: self.update_plot(None, None))

        topbar = QHBoxLayout()
        topbar.addWidget(self.btn_load)
        topbar.addWidget(self.btn_reset)
        topbar.addWidget(self.btn_export_bt)   # ★ NEW
        topbar.addStretch(1)
        topbar.addWidget(QLabel("옵션:"))
        topbar.addWidget(self.chk_zscore)
        # topbar.addWidget(self.chk_median)
        topbar.addWidget(self.chk_align)

        topbar.addSpacing(12)
        topbar.addWidget(QLabel("AUT:"))
        #topbar.addWidget(self.chk_aut_tl)
        topbar.addWidget(self.chk_aut_st)
        topbar.addWidget(self.chk_aut_bt)
        topbar.addWidget(QLabel("윈도우(s):"))
        topbar.addWidget(self.txt_aut_win)

        layout = QVBoxLayout()
        layout.addLayout(topbar)
        layout.addWidget(self.view)

        container = QWidget()
        container.setLayout(layout)
        self.setCentralWidget(container)

        self.data_store = {}

    # ---- Plotly + WebChannel 포함된 HTML 생성 ----
    def _build_html_with_webchannel(self, fig, div_id="ppgdiv"):
        inner = fig.to_html(include_plotlyjs="cdn", full_html=False, div_id=div_id)
        return f"""<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8" />
  <script src="qrc:///qtwebchannel/qwebchannel.js"></script>
</head>
<body>
  {inner}
  <script>
  (function() {{
    function pickRange(ev) {{
      var keys = ['xaxis','xaxis2','xaxis3','xaxis4','xaxis5','xaxis6','xaxis7','xaxis8','xaxis9','xaxis10'];
      for (var i=0;i<keys.length;i++) {{
        var k = keys[i];
        var a0 = ev[k + '.range[0]'];
        var a1 = ev[k + '.range[1]'];
        if (a0 !== undefined && a1 !== undefined) return [a0, a1];
      }}
      return null;
    }}
    function toSec(v) {{
      if (typeof v === 'number') return v;
      var d = new Date(v);
      return isNaN(d) ? null : (d.getTime()/1000.0);
    }}
    function bindRelayout() {{
      var gd = document.getElementById("{div_id}") || document.querySelector(".plotly-graph-div");
      if (!gd) return setTimeout(bindRelayout, 50);
      if (gd.__relayoutBound) return;
      gd.__relayoutBound = true;

      gd.on('plotly_relayout', function(ev) {{
        for (var k in ev) {{
          if (k.endsWith('.autorange') && ev[k] === true) {{
            new QWebChannel(qt.webChannelTransport, function(channel) {{
              channel.objects.bridge.on_relayout(-1, -1);
            }});
            return;
          }}
        }}
        var rng = pickRange(ev);
        if (!rng) return;
        var xmin = toSec(rng[0]), xmax = toSec(rng[1]);
        if (xmin == null || xmax == null) return;

        new QWebChannel(qt.webChannelTransport, function(channel) {{
          channel.objects.bridge.on_relayout(xmin, xmax);
        }});
      }});
    }}
    if (document.readyState === 'complete' || document.readyState === 'interactive') {{
      setTimeout(bindRelayout, 0);
    }} else {{
      document.addEventListener('DOMContentLoaded', bindRelayout);
    }}
  }})();
  </script>
</body>
</html>"""

    def load_and_plot(self):
        files, _ = QFileDialog.getOpenFileNames(self, "PPG 텍스트 파일 선택", "", "Text Files (*.txt)")
        if not files: return

        all_times, all_values = [], []
        for file in sorted(files):
            t, v = parse_ppg_txt_file(file)
            all_times.extend(t); all_values.extend(v)
        if len(all_values) < 10: return

        self.data_store['times'] = all_times
        self.data_store['values'] = np.asarray(all_values, dtype=float)
        self.data_store['t0'] = self.data_store['times'][0]
        self.data_store['time_sec'] = np.array([(ti - self.data_store['t0']).total_seconds() for ti in self.data_store['times']], dtype=float)
        self.data_store['fs'] = estimate_fs_from_times(self.data_store['times'])
        if abs(self.data_store['fs'] - 250.0) > 20:
            self.data_store['fs'] = 250.0

        self.update_plot(None, None)

    def update_plot(self, xmin, xmax):
        if not self.data_store: return

        time_sec = self.data_store['time_sec']
        values   = self.data_store['values']
        fs_full  = self.data_store['fs']

        is_reset = (xmin is None or xmax is None or (xmin == -1 and xmax == -1))
        if is_reset:
            mask = np.ones_like(time_sec, dtype=bool)
        else:
            mask = (time_sec >= xmin) & (time_sec <= xmax)

        t_slice = time_sec[mask]
        v_slice = values[mask]
        if len(v_slice) < 10:
            return

        times_slice = [t for t, m in zip(self.data_store['times'], mask) if m]
        fs = estimate_fs_from_times(times_slice)
        if not (10 <= fs <= 1000):
            fs = fs_full

        sqi_raw = compute_sqi(v_slice)

        LOWCUT, HIGHCUT = 0.3, 8.0
        ORDER, RS = 4, 30
        try:
            filtered = cheby2_bandpass_sos(v_slice, fs, LOWCUT, HIGHCUT, ORDER, RS)
        except Exception as e:
            print(f"[Filter Error] {e}")
            filtered = v_slice.copy()

        sqi_filtered = compute_sqi(filtered)

        # if self.chk_median.isChecked():
        #     filtered = median_filter(filtered, size=5)
        if self.chk_zscore.isChecked():
            v_slice_norm = zscore(v_slice)
            filtered     = zscore(filtered)
        else:
            v_slice_norm = v_slice

        env_win  = max(int(0.75 * fs), 3)
        envelope = moving_avg(filtered, env_win)

        valley_idx = detect_valleys(filtered, fs, max_bpm=180, prominence_scale=0.6)
        valley_t   = t_slice[valley_idx] if len(valley_idx)>0 else np.array([])
        valley_y   = filtered[valley_idx] if len(valley_idx)>0 else np.array([])

        freqs, mag = compute_fft(filtered, fs)

        # 표시용 디시메이션
        tx_d, raw_d = decimate_for_display(t_slice, v_slice_norm, max_points=8000)
        _,    fil_d = decimate_for_display(t_slice, filtered,     max_points=8000)
        _,    env_d = decimate_for_display(t_slice, envelope,     max_points=8000)

        # Overlay 정렬
        if self.chk_align.isChecked():
            raw_mean = float(np.mean(v_slice_norm))
            fil_mean = float(np.mean(filtered))
            filtered_overlay = filtered + (raw_mean - fil_mean)
        else:
            filtered_overlay = filtered
        _, fil_ov_d = decimate_for_display(t_slice, filtered_overlay, max_points=8000)

        # --- AUT 계산 ---
        try:
            aut_win = float(self.txt_aut_win.text())
            if aut_win <= 0: aut_win = 2.0
        except:
            aut_win = 2.0

        #aut_t = aut_raw = aut_fil = np.array([])
        #if self.chk_aut_tl.isChecked():
           # aut_t, aut_raw, aut_fil = compute_aut_timeline(
                #t_slice, v_slice_norm, filtered, fs,
                #win_sec=aut_win, stride_sec=max(0.5, aut_win/2), sqi_thr=0.7, smooth_n=5
            #)

        wtime = wmean_raw = wmean_fil = np.array([])
        if self.chk_aut_st.isChecked():
            wtime, wmean_raw, wmean_fil = compute_aut_stacked(
                v_slice_norm, filtered, fs,
                win_sec=aut_win, stride_sec=max(0.5, aut_win/2), sqi_thr=0.7
            )

        phase = beat_raw = beat_fil = np.array([])
        n_beats = 0
        if self.chk_aut_bt.isChecked():
            phase, beat_raw, beat_fil, n_beats = compute_aut_stacked_beats(
                v_slice_norm, filtered, filtered, valley_idx, sqi_thr=0.7, target_len=200
            )

        # ★ NEW: 내보내기용 데이터 저장
        self.data_store['aut_phase'] = phase
        self.data_store['aut_beat_raw'] = beat_raw
        self.data_store['aut_beat_fil'] = beat_fil
        self.data_store['aut_n_beats'] = int(n_beats)

        # --- Figure 구성: 행 수 가변 ---
        extra_rows = 0
        #if len(aut_t) > 0: extra_rows += 1
        if len(wtime) > 0: extra_rows += 1
        if len(phase) > 0: extra_rows += 1
        rows = 4 + extra_rows

        titles = [
            "PPG (Raw)",
            "Filtering (BPF + Envelope + Valleys)",
            "Overlay: Raw vs Filtered (selected region)",
            "FFT Magnitude (0–10 Hz)"
        ]
        #if len(aut_t) > 0:
            #titles.append("AUT (quality-weighted mean, timeline)")
        if len(wtime) > 0:
            titles.append("AUT (stacked mean over good fixed windows)")
        if len(phase) > 0:
            titles.append(f"AUT (beat-wise stacked mean, valley↔valley) — n={n_beats}")

        fig = make_subplots(
            rows=rows, cols=1, shared_xaxes=False, vertical_spacing=0.12,
            subplot_titles=tuple(titles)
        )

        # (1) Raw
        fig.add_trace(go.Scatter(x=tx_d, y=raw_d, mode='lines',
                                 line=dict(width=1), name='PPG Raw', opacity=0.9),
                      row=1, col=1)

        # (2) Filtered + Envelope + Valleys
        fig.add_trace(go.Scatter(x=tx_d, y=fil_d, mode='lines',
                                 line=dict(width=1.6), name='Filtered', opacity=0.8),
                      row=2, col=1)
        fig.add_trace(go.Scatter(x=tx_d, y=env_d, mode='lines',
                                 line=dict(width=2.2), name='Envelope', opacity=0.6),
                      row=2, col=1)
        if len(valley_idx) > 0:
            fig.add_trace(go.Scatter(x=valley_t, y=valley_y, mode='markers',
                                     marker=dict(size=6, symbol='circle'),
                                     name='Valleys'),
                          row=2, col=1)

        # (3) Overlay
        fig.add_trace(go.Scatter(x=tx_d, y=raw_d, mode='lines',
                                 line=dict(width=1), name='PPG Raw',
                                 opacity=0.9, showlegend=False),
                      row=3, col=1)
        fig.add_trace(go.Scatter(x=tx_d, y=fil_ov_d, mode='lines',
                                 line=dict(width=1.6), name='Filtered',
                                 opacity=0.9, showlegend=False),
                      row=3, col=1)

        # (4) FFT (0–10 Hz)
        if len(freqs) > 0:
            mask_fft = (freqs >= 0.0) & (freqs <= 10.0)
            fig.add_trace(go.Scatter(x=freqs[mask_fft], y=mag[mask_fft], mode='lines',
                                     line=dict(width=1.2), name='FFT |Y(f)|'),
                          row=4, col=1)

        row_idx = 5
        #if len(aut_t) > 0:
            #fig.add_trace(go.Scatter(x=aut_t, y=aut_raw, mode='lines',
                                     #line=dict(width=2), name='AUT Raw'),
                          #row=row_idx, col=1)
            #fig.add_trace(go.Scatter(x=aut_t, y=aut_fil, mode='lines',
                                     #line=dict(width=2), name='AUT Filtered'),
                          #row=row_idx, col=1)
            #fig.update_xaxes(title_text="Time (s)", row=row_idx, col=1, showticklabels=True)
            #fig.update_yaxes(title_text="AUT", row=row_idx, col=1)
            #row_idx += 1

        if len(wtime) > 0:
            fig.add_trace(go.Scatter(x=wtime, y=wmean_raw, mode='lines',
                                     line=dict(width=2), name='Stacked AUT Raw'),
                          row=row_idx, col=1)
            fig.add_trace(go.Scatter(x=wtime, y=wmean_fil, mode='lines',
                                     line=dict(width=2), name='Stacked AUT Filtered'),
                          row=row_idx, col=1)
            fig.update_xaxes(title_text="Window Time (s)", row=row_idx, col=1, showticklabels=True)
            fig.update_yaxes(title_text="AUT (stacked, a.u.)", row=row_idx, col=1)
            row_idx += 1

        if len(phase) > 0:
            fig.add_trace(go.Scatter(x=phase, y=beat_raw, mode='lines',
                                     line=dict(width=2), name='Beat AUT Raw'),
                          row=row_idx, col=1)
            fig.add_trace(go.Scatter(x=phase, y=beat_fil, mode='lines',
                                     line=dict(width=2), name='Beat AUT Filtered'),
                          row=row_idx, col=1)
            fig.update_xaxes(title_text="Normalized Beat Phase (0–1)", row=row_idx, col=1, showticklabels=True)
            fig.update_yaxes(title_text="AUT (beat-wise, a.u.)", row=row_idx, col=1)
            fig.add_annotation(
                text=f"n={n_beats}", x=0.98, y=0.92,
                xref=f"x{row_idx} domain", yref=f"y{row_idx} domain",
                showarrow=False, font=dict(size=12)
            )

        # 축/레이아웃
        fig.update_xaxes(title_text="Time (s)", row=1, col=1, showticklabels=True)
        fig.update_yaxes(title_text="Amplitude", row=1, col=1)
        fig.update_xaxes(title_text="Time (s)", row=2, col=1, showticklabels=True)
        fig.update_yaxes(title_text="Filtered", row=2, col=1)
        fig.update_xaxes(title_text="Time (s)", row=3, col=1, showticklabels=True)
        fig.update_yaxes(title_text="Amplitude", row=3, col=1)
        fig.update_xaxes(title_text="Frequency (Hz)", row=4, col=1, showticklabels=True)
        fig.update_yaxes(title_text="Magnitude", row=4, col=1)

        # 1~3패널 x축 매칭
        fig.update_layout(xaxis2_matches='x1', xaxis3_matches='x1')

        title_text = f"PPG (fs≈{fs:.1f} Hz) — Raw SQI: {sqi_raw:.2f} / Filtered SQI: {sqi_filtered:.2f}"
        fig.update_layout(
            title=dict(text=title_text, font=dict(size=18, color='black'), x=0.5, xanchor='center'),
            template="plotly_white", hovermode="x unified",
            height=1120 + 160*(extra_rows-2) if extra_rows>2 else (1120 if extra_rows==2 else (1040 if extra_rows==1 else 920)),
            margin=dict(l=80, r=50, t=100, b=60), legend=dict(orientation="h", yanchor="bottom", y=1.02, x=0)
        )

        html = self._build_html_with_webchannel(fig, div_id="ppgdiv")
        self.view.setHtml(html, baseUrl=QUrl.fromLocalFile(os.getcwd()))

    # ★ NEW: AUT(beat) 내보내기
    def export_aut_beats(self):
        phase = self.data_store.get('aut_phase', np.array([]))
        beat_r = self.data_store.get('aut_beat_raw', np.array([]))
        beat_f = self.data_store.get('aut_beat_fil', np.array([]))
        n_beats = self.data_store.get('aut_n_beats', 0)

        if phase.size == 0 or beat_r.size == 0 or beat_f.size == 0 or n_beats == 0:
            QMessageBox.information(self, "알림", "내보낼 AUT(beat) 데이터가 없습니다.\n그래프에서 AUT(한파형)를 켠 뒤 데이터가 보일 때 저장하세요.")
            return

        ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
        default_name = f"AUT_beatwise_n{n_beats}_{ts}.txt"
        path, _ = QFileDialog.getSaveFileName(self, "AUT(beat) TXT로 저장", default_name, "Text Files (*.txt)")
        if not path:
            return

        try:
            with open(path, "w", encoding="utf-8") as f:
                f.write("# AUT (beat-wise stacked mean, valley↔valley)\n")
                f.write(f"# n_beats={n_beats}\n")
                f.write("# columns: phase(0..1), beat_raw, beat_filtered\n")
                for p, r, v in zip(phase, beat_r, beat_f):
                    f.write(f"{p:.6f},{r:.9f},{v:.9f}\n")
        except Exception as e:
            QMessageBox.critical(self, "오류", f"파일 저장 중 오류가 발생했습니다:\n{e}")
            return

        QMessageBox.information(self, "완료", f"저장 완료:\n{path}")

# ---- run ----
if __name__ == "__main__":
    os.environ["QT_QPA_PLATFORM_PLUGIN_PATH"] = os.path.join(sys.prefix, 'Lib', 'site-packages', 'PyQt5', 'Qt', 'plugins', 'platforms')
    app = QApplication(sys.argv)
    window = PlotWindow()
    window.show()
    sys.exit(app.exec_())

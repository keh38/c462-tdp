function R = analyzeTappingTrial(jsonFile, options)
% ANALYZETAPPINGTRIAL -- tap raster analysis of one recorded tapping trial
%
%   R = analyzeTappingTrial(jsonFile)
%   R = analyzeTappingTrial(jsonFile, TapSource=..., PiezoTaps=..., ControllerOffset=...)
%
%  (Nicole's analyzePatternTapping, renamed: it handles drifting pacers as well as
%  repeating patterns, piezo taps and controller presses.)
%
%  jsonFile is the path to a trial file the HTS wrote (<run>-TrialNNN.json: since
%  the C462.Tapping engine a TrialRecord, before it a TappingTrialData; both have
%  .trial, .pacerLog, .distractorLog). The matching Stimulus-card recording is the
%  same path with .json -> .wav:
%     channel 1 = tap sensor (the piezo, when there is one)
%     channel 2 = pacer-element onset pulses (1 kHz loopback fiducials)
%
%  TAP SOURCE. The trial's tapSource says what the participant tapped with:
%     Piezo       taps detected on channel 1 offline (hts.analyzeTaps), or, with
%                 PiezoTaps="engine", as the HTS detected them live (the taps that
%                 drove any tap-evoked sound)
%     Controller  button presses from <run>-logs\<trial>.taps.csv, placed on this
%                 WAV by the capture's packet table (tapping.packetClockMap, as the
%                 HTS's calibration places them). Tap time = the press's registration;
%                 ControllerOffset="calibration" adds the calibrated press-to-piezo-
%                 dip offset instead. Works with whichever controller was used.
%  Older files without tapSource are taken as Piezo. See tapping.trialTapTimes.
%
%  Two pacer types are supported; the mode is chosen from the trial:
%
%  'dynamic'  (PacerPattern empty, PacerIntervals given)
%     The pacer is a non-repeating metronome whose inter-onset interval drifts
%     over the sequence (PacerIntervals lists every interval). There is no
%     repeat to fold on, so the raster is aligned to EACH metronome onset:
%     row k = fiducial pulse k, and every tap whose NEAREST pulse is k (i.e.
%     that falls between the midpoints to the neighbouring pulses) is plotted
%     at tapTime - pulseTime(k). Each tap appears exactly once.
%     Tap-to-onset asynchronies are returned per tap and per pulse.
%     A pacer silent tail (PacerSilentTail) still has its fiducials: the last
%     PacerSilentTail onsets are kept (continuation tapping) and marked
%     "pacer silent" in the raster and asynchrony plots.
%
%  'pattern'  (PacerPattern non-empty)
%     The original folded analysis. PacerPattern is the sequence of intervals
%     tiled to build the repeating pacer; its LENGTH, N, is the number of
%     elements per repeat. Both event trains are folded purely by COUNT: repeat
%     r starts at the (r-1)*N+1-th fiducial pulse, and any event is placed at
%     its own time minus that repeat's first-pulse time.
%
%  Figure:
%     bottom    : full waveform, tap and pulse overplotted (both normalized to
%                 the peak tap amplitude; to the peak pulse for presses), light
%                 vertical onset markers
%     top-left  : tap-template summary (piezo detected offline); otherwise the
%                 asynchrony histogram (tap re nearest onset)
%     top-right : tap raster (per-onset or folded, by mode), time upward
%     dynamic mode also adds, above the waveform and sharing its time axis:
%       asynchrony vs time : tap - onset (ms) of each onset's paired tap,
%                            plus extra taps in the same window (grey x)
%       IOI vs time        : measured metronome interval (ms) at each
%                            interval's midpoint, plus the distractor's
%                            intervals (orange) if the trial logged one,
%                            and tap-evoked sound intervals (green) if a
%                            <stem>-Feedback.wav exists (ch2 = sound pulses)
%
%  Name-Value options:
%    TapSource        - "auto" (the trial's), "piezo" or "controller" (default "auto")
%    PiezoTaps        - "wav" (detect offline, default) or "engine" (the HTS's live detections)
%    ControllerOffset - "none" (press registration, default) or "calibration"
%
%  Tap-evoked sounds: the markers on <stem>-Feedback.wav ch2, put on this WAV's
%  clock by the two captures' packet tables (<run>-logs) when they're there,
%  otherwise by cross-correlating the two recordings' piezo channels (older
%  files; needs the piezo on both cards).
%  Distractor onsets: the trial's distractorLog, put on this WAV's clock by lining
%  up its pacerLog with the detected pulses (DSP block size found, not assumed).

%% ---- 0. Arguments ----------------------------------------------------------
arguments
    jsonFile {mustBeTextScalar}
    options.TapSource (1,1) string {mustBeMember(options.TapSource, ["auto", "piezo", "controller"])} = "auto"
    options.PiezoTaps (1,1) string {mustBeMember(options.PiezoTaps, ["wav", "engine"])} = "wav"
    options.ControllerOffset (1,1) string {mustBeMember(options.ControllerOffset, ["none", "calibration"])} = "none"
end
jsonFile = char(jsonFile);

%% ---- 1. Load trial, pick the analysis mode, check the wav path -------------
s = jsondecode(fileread(jsonFile));
trial = s.trial;

pacerPattern   = getNumericField(trial, 'PacerPattern');
pacerIntervals = getNumericField(trial, 'PacerIntervals');

if ~isempty(pacerPattern)
    mode = 'pattern';
elseif ~isempty(pacerIntervals)
    mode = 'dynamic';
else
    error('analyzeTappingTrial:pattern', ...
        'Both PacerPattern and PacerIntervals are empty; nothing to align taps to.');
end

[pth, stem] = fileparts(jsonFile);
wavFile = fullfile(pth, [stem '.wav']);
if ~isfile(wavFile)
    error('analyzeTappingTrial:wav', ...
        'No matching .wav found next to the .json: %s', wavFile);
end

%% ---- 2. Read wav, split channels ------------------------------------------
[X, fs] = audioread(wavFile);
if size(X, 2) < 2
    error('analyzeTappingTrial:channels', ...
        'Expected a 2-channel wav (ch1 = tap, ch2 = pulse); got %d channel(s).', size(X,2));
end
tap   = X(:, 1);
pulse = X(:, 2);

%% ---- 3. Detect event trains (reuse existing analyzers) ---------------------
pulseTimes = hts.detectAudioPulses(pulse, 'Fs', fs);
pulseTimes = sort(pulseTimes(:));

% taps: piezo offline (as before), or the trial's tap source (tapping.trialTapTimes)
T = tapping.trialTapTimes(jsonFile, s, fs, struct( ...
    'TapSource', options.TapSource, ...
    'PiezoTaps', ternary(options.PiezoTaps == "engine", "engine", "none"), ...
    'ControllerOffset', options.ControllerOffset));
template = [];
if strcmp(T.source, 'Piezo') && strcmp(T.from, 'none')
    [tapTime, tapAmplitude, template] = hts.analyzeTaps(tap, fs);
    [tapTime, order] = sort(tapTime(:));
    tapAmplitude = tapAmplitude(:);
    tapAmplitude = tapAmplitude(order);
    T.from = 'wav';
    T.note = 'piezo taps detected offline (hts.analyzeTaps)';
else
    tapTime = T.time;
    tapAmplitude = T.amplitude;
end
fprintf('[taps] %s: %s.\n', T.source, T.note);

if isempty(pulseTimes)
    error('analyzeTappingTrial:pulses', 'No fiducial pulses detected on channel 2.');
end

%% ---- 4. Common results ----------------------------------------------------
R = struct();
R.mode         = mode;
R.fs           = fs;
R.tap          = tap;
R.pulse        = pulse;
R.pulseTimes   = pulseTimes;
R.tapTime      = tapTime;
R.tapAmplitude = tapAmplitude;
R.template     = template;            % [] unless piezo taps were detected offline
R.tapSource    = T.source;            % 'Piezo' | 'Controller'
R.tapTimesFrom = T.from;              % 'wav' | 'engine' | 'logs'
R.readGapUs    = T.readGapUs;         % presses: reader gap before each (us); NaN for piezo
R.controllerOffsetMs = T.offsetMs;    % added to presses (0 = registration)
R.controller   = getStructField(s, 'controller');   % controller trials: IDs as read at the start
R.pacerSilentTail = 0;
if isfield(trial, 'PacerSilentTail'), R.pacerSilentTail = double(trial.PacerSilentTail); end
% distractor onsets from the json log, shifted onto the recording's clock
% (empty if the trial has no distractor or no logs)
R.distractorTimes = alignedDistractorTimes(s, pulseTimes);
% tap-evoked (feedback) sounds from <stem>-Feedback.wav, on the recording's
% clock (empty if there is no feedback recording)
runStem = regexprep(stem, '-(Trial\d+|Setup)$', '');
logStem = fullfile(pth, [runStem '-logs'], stem);
[R.feedbackTimes, R.feedbackLatency] = feedbackSoundTimes( ...
    fullfile(pth, [stem '-Feedback.wav']), tap, fs, tapTime, logStem);

%% ---- 5. Mode-specific alignment -------------------------------------------
switch mode
    case 'dynamic'
        R = alignDynamic(R, trial, pacerIntervals);
    case 'pattern'
        R = foldPattern(R, trial, pacerPattern);
end

%% ---- 6. Figure -------------------------------------------------------------
buildFigure(R, stem);
end


% ============================================================================
function R = alignDynamic(R, trial, pacerIntervals)
% Align taps to every metronome onset (no folding).

p  = R.pulseTimes;
t  = R.tapTime;
nP = numel(p);
nT = numel(t);

% ---- measured inter-onset intervals; edge rows borrow the adjacent IOI ----
ioi = diff(p);
if nP >= 2
    prevGap = [ioi(1); ioi];                     % p(k) - p(k-1)
    nextGap = [ioi; ioi(end)];                   % p(k+1) - p(k)
else
    prevGap = 1; nextGap = 1;                    % single pulse: 1 s either side
end

% ---- nearest-onset assignment: each tap belongs to exactly one pulse ------
% Bin edges are the midpoints between onsets; outer edges half an IOI beyond
% the first/last onset, so taps well outside the sequence are left out.
edges = [p(1) - prevGap(1)/2; (p(1:end-1) + p(2:end))/2; p(end) + nextGap(end)/2];
tapPulse = discretize(t, edges);                 % nT x 1, NaN outside sequence
tapAsyn  = nan(nT, 1);
ok       = ~isnan(tapPulse);
tapAsyn(ok) = t(ok) - p(tapPulse(ok));           % tap - onset (s); <0 = anticipates

% per-pulse asynchrony: the assigned tap closest to the onset (NaN = missed)
pulseAsyn = nan(nP, 1);
nTapsPer  = accumarray(tapPulse(ok), 1, [nP 1]);
idxOk     = find(ok);
for j = 1:numel(idxOk)
    i = idxOk(j); k = tapPulse(i);
    if isnan(pulseAsyn(k)) || abs(tapAsyn(i)) < abs(pulseAsyn(k))
        pulseAsyn(k) = tapAsyn(i);
    end
end

% ---- peri-onset raster: every tap between previous and next onset --------
rasX = []; rasRow = []; rasNear = [];
for k = 1:nP
    in = find(t > p(k) - prevGap(k) & t < p(k) + nextGap(k));
    rasX    = [rasX;    t(in) - p(k)];                   %#ok<AGROW>
    rasRow  = [rasRow;  repmat(k, numel(in), 1)];        %#ok<AGROW>
    rasNear = [rasNear; tapPulse(in) == k];              %#ok<AGROW>
end

% ---- nominal vs measured intervals (unit + alignment auto-detected) ------
cands = [1, 1e-3];                                % s, ms
if nP >= 2
    [~, ki]   = min(abs(median(pacerIntervals)*cands - median(ioi)));
    unitScale = cands(ki);
else
    unitScale = 1e-3;
end
nomInt = unitScale * pacerIntervals;
nI     = numel(nomInt);

% PacerIntervals may or may not include a leading interval before onset 1;
% pick the shift that best matches the measured IOIs.
bestErr = inf; shift = 0;
for sft = 0:min(1, nI-1)
    L = min(nP-1, nI-sft);
    if L < 1, continue; end
    e = median(abs(ioi(1:L) - nomInt(sft+(1:L))));
    if e < bestErr, bestErr = e; shift = sft; end
end
L = max(min(nP-1, nI-shift), 0);
ioiErr = ioi(1:L) - nomInt(shift+(1:L));         % measured - nominal (s)

% ---- distractor onset ------------------------------------------------------
% Preferred: the first logged distractor onset, on the recording's clock;
% leadPulses = pacer onsets that come before it. Fallback (no log): LeadIn,
% a duration in interval units.
leadPulse = 0;
hasDistractor = ~isempty(getNumericField(trial, 'DistractorIntervals')) || ...
                ~isempty(getNumericField(trial, 'DistractorPattern'));
if ~isempty(R.distractorTimes)
    leadPulse = nnz(p < R.distractorTimes(1) - 0.005);
elseif hasDistractor && isfield(trial, 'LeadIn') && double(trial.LeadIn) > 0
    onsetNom  = [0; cumsum(pacerIntervals(shift+1:end))];
    leadPulse = find(onsetNom >= double(trial.LeadIn), 1) - 1;   % pacer-only onsets
    if isempty(leadPulse), leadPulse = 0; end
end

% ---- pacer silent tail: the last PacerSilentTail onsets have fiducials but no sound
silentFrom = 0;                                  % first silent onset (0 = none)
if R.pacerSilentTail > 0 && nP > R.pacerSilentTail
    silentFrom = nP - R.pacerSilentTail + 1;
end

% ---- diagnostics ----------------------------------------------------------
nMissed = nnz(isnan(pulseAsyn));
nExtra  = sum(max(nTapsPer - 1, 0));
fprintf(['[dynamic] %d onsets (%d nominal intervals, read as %s), %d taps; ', ...
         'IOI %.0f-%.0f ms. Asynchrony mean %.1f ms, SD %.1f ms; ', ...
         '%d onsets without a tap, %d extra taps.\n'], ...
    nP, nI, ternary(unitScale==1e-3,'ms','s'), nT, ...
    1e3*min([ioi; NaN]), 1e3*max([ioi; NaN]), ...
    1e3*mean(pulseAsyn, 'omitnan'), 1e3*std(pulseAsyn, 'omitnan'), nMissed, nExtra);

if silentFrom > 0
    fprintf('[dynamic] pacer silent from onset %d (last %d): asynchrony mean %.1f ms there.\n', ...
        silentFrom, R.pacerSilentTail, 1e3*mean(pulseAsyn(silentFrom:end), 'omitnan'));
end
if ~(nP == nI || nP == nI + 1)
    warning('analyzeTappingTrial:pulseCount', ...
        ['Detected %d onsets but PacerIntervals has %d entries -- check for ', ...
         'missed or spurious pulse detections.'], nP, nI);
end
if L >= 1 && median(abs(ioiErr)) > 0.010
    warning('analyzeTappingTrial:ioiMismatch', ...
        ['Measured IOIs differ from PacerIntervals by a median of %.1f ms; ', ...
         'onsets may be misaligned with the nominal sequence.'], 1e3*median(abs(ioiErr)));
end

% ---- package ---------------------------------------------------------------
R.pacerIntervals = nomInt;          % nominal intervals (s)
R.intervalShift  = shift;           % ioi(j) <-> pacerIntervals(j+shift)
R.unitScale      = unitScale;       % 1 => intervals in s, 1e-3 => ms
R.ioi            = ioi;             % measured inter-onset intervals (s)
R.ioiError       = ioiErr;          % measured - nominal IOI (s)
R.prevGap        = prevGap;         % nP x 1, interval to previous onset (s)
R.nextGap        = nextGap;         % nP x 1, interval to next onset (s)
R.tapPulse       = tapPulse;        % nT x 1, nearest onset index (NaN outside)
R.tapAsyn        = tapAsyn;         % nT x 1, tap - nearest onset (s)
R.pulseAsyn      = pulseAsyn;       % nP x 1, closest tap - onset (s), NaN = missed
R.tapsPerPulse   = nTapsPer;        % nP x 1
R.rasterX        = rasX;            % peri-onset raster points (s)
R.rasterRow      = rasRow;          %   ... their onset index
R.rasterNearest  = logical(rasNear);       %   ... true if that onset is the tap's nearest
R.leadPulses     = leadPulse;       % pacer-only onsets before the distractor
R.silentFrom     = silentFrom;      % first onset of the pacer's silent tail (0 = none)
end


% ============================================================================
function R = foldPattern(R, trial, pacerPattern)
% Original count-based fold for repeating pacer patterns.

pulseTimes = R.pulseTimes;
tapTime    = R.tapTime;
N  = numel(pacerPattern);
nP = numel(pulseTimes);

% Repeat r is defined purely by count: it starts at the (r-1)*N+1-th fiducial.
firstPulseIdx   = (1:N:nP).';
cycleStartTimes = pulseTimes(firstPulseIdx);
nCycles         = numel(cycleStartTimes);

pulseRepeat = floor((0:nP-1).'/N) + 1;
pulseWrapX  = pulseTimes - cycleStartTimes(pulseRepeat);

edges     = [cycleStartTimes; inf];
tapRepeat = discretize(tapTime, edges);           % NaN for taps before the 1st pulse
valid     = ~isnan(tapRepeat);
tapWrapX  = nan(numel(tapTime), 1);
tapWrapX(valid) = tapTime(valid) - cycleStartTimes(tapRepeat(valid));

% Nominal geometry, ms/s auto-detected against the measured repeat period
sumInt        = sum(pacerPattern);
repeatPeriods = diff(cycleStartTimes);
if ~isempty(repeatPeriods)
    measPeriod = median(repeatPeriods);
elseif nP >= 2
    measPeriod = median(diff(pulseTimes)) * N;
else
    measPeriod = NaN;
end

cands = [1, 1e-3];
if isfinite(measPeriod) && sumInt > 0
    [~, ki]   = min(abs(sumInt*cands - measPeriod));
    unitScale = cands(ki);
else
    unitScale = 1e-3;
end
refPos        = unitScale * [0; cumsum(pacerPattern(1:end-1))];
patternPeriod = unitScale * sumInt;

if isfield(trial, 'LeadIn') && sumInt > 0
    leadCycles = round(double(trial.LeadIn) / sumInt);
else
    leadCycles = 0;
end

% Drift diagnostic
if numel(repeatPeriods) >= 2
    cvPeriod = std(repeatPeriods) / mean(repeatPeriods);
else
    cvPeriod = NaN;
end

fprintf(['[pattern] %d pulses (%d repeats x N=%d), %d taps folded. ', ...
         'Nominal period %.3f s (intervals read as %s); ', ...
         'measured %.3f s (CV %.1f%%); distractor on at repeat %d.\n'], ...
    nP, nCycles, N, nnz(valid), patternPeriod, ternary(unitScale==1e-3,'ms','s'), ...
    measPeriod, 100*cvPeriod, leadCycles+1);

if isfinite(cvPeriod) && cvPeriod > 0.02
    warning('analyzeTappingTrial:periodUnstable', ...
        ['Repeat period varies (CV = %.1f%%). Count-based wrapping assumes exactly ', ...
         'N=%d fiducials per repeat -- check for extra or missed pulses.'], 100*cvPeriod, N);
end
if isfinite(measPeriod) && patternPeriod > 0 && abs(measPeriod/patternPeriod - 1) > 0.05
    warning('analyzeTappingTrial:periodMismatch', ...
        ['Measured repeat period (%.3f s) differs from nominal (%.3f s) by %.0f%%. ', ...
         'The N=%d count likely does not match the fiducials per repeat.'], ...
        measPeriod, patternPeriod, 100*(measPeriod/patternPeriod - 1), N);
end

R.patternLength   = N;
R.cycleStartTimes = cycleStartTimes;
R.nCycles         = nCycles;
R.pulseRepeat     = pulseRepeat;
R.pulseWrapX      = pulseWrapX;
R.tapRepeat       = tapRepeat;
R.tapWrapX        = tapWrapX;
R.refPos          = refPos;
R.patternPeriod   = patternPeriod;
R.measPeriod      = measPeriod;
R.periodCV        = cvPeriod;
R.leadCycles      = leadCycles;
R.unitScale       = unitScale;
end


% ============================================================================
function buildFigure(R, name)

isDyn = strcmp(R.mode, 'dynamic');

fig = figure('Name', 'Tapping analysis', 'Color', 'w');
try
    fig.Position(3:4) = [1100, 800 + 300*isDyn];
    movegui(fig, 'onscreen');
catch
end

% template | raster occupy rows 1-3. Dynamic mode adds two full-width strips
% (asynchrony vs time, IOI vs time); the waveform strip is the last row.
nRows  = 4 + 2*isDyn;
tOuter = tiledlayout(fig, nRows, 2, 'TileSpacing', 'compact', 'Padding', 'compact');

axTL = nexttile(tOuter, 1, [3 1]);
if ~isempty(R.template)
    hts.plotTapTemplate(axTL, R.template);
else
    drawAsynchronyHistogram(axTL, R);
end

axRas = nexttile(tOuter, 2, [3 1]);
switch R.mode
    case 'dynamic', drawDynamicRaster(axRas, R);
    case 'pattern', drawPatternRaster(axRas, R);
end

axTime = gobjects(0);
if isDyn
    axA = nexttile(tOuter, 7, [1 2]);
    drawAsynchronyTime(axA, R);
    axI = nexttile(tOuter, 9, [1 2]);
    drawIoiTime(axI, R);
    axTime = [axA axI];
end

axW = nexttile(tOuter, 2*nRows - 1, [1 2]);
drawWaveform(axW, R);
if ~isempty(axTime)
    linkaxes([axTime axW], 'x');                  % zooming one zooms all
    xlim(axW, [0, numel(R.tap)/R.fs]);
end

title(tOuter, strrep(name, '_', '\_'), 'FontWeight', 'bold', 'Interpreter', 'tex');
end


% ============================================================================
function drawWaveform(ax, R)
% Tap and pulse overplotted on a single baseline, both normalized to the peak
% tap amplitude; light vertical lines mark detected onsets.

t = (0:numel(R.tap)-1).' / R.fs;
if strcmp(R.tapSource, 'Piezo')
    m = max(abs(R.tap)) + eps;
else
    m = max(abs(R.pulse)) + eps;              % presses: channel 1 may hold no taps at all
end
tapN   = R.tap   / m;
pulseN = R.pulse / m;

ymax = max([1, max(abs(pulseN))]);
yl   = [-1.05*ymax, 1.05*ymax];

hold(ax, 'on');
hPO  = drawEventLines(ax, R.pulseTimes, yl, [0.70 0.80 1.00], '-');
hTO  = drawEventLines(ax, R.tapTime,    yl, [1.00 0.80 0.70], '-');
hTap = plot(ax, t, tapN,   'Color', [0.15 0.15 0.15]);
hPul = plot(ax, t, pulseN, 'Color', [0.35 0.35 0.55]);
hold(ax, 'off');

set([hPO hTO], 'LineWidth', 0.5);
ylim(ax, yl);
xlim(ax, [t(1) t(end)]);
xlabel(ax, 'time (s)');
ylabel(ax, 'norm. amplitude');
title(ax, 'Recording with detected pulses and taps');

hTap.DisplayName = ternary(strcmp(R.tapSource, 'Piezo'), 'tap', 'line-in L');
hPul.DisplayName = 'pulse';
hPO.DisplayName  = 'pulse onset';
hTO.DisplayName  = ternary(strcmp(R.tapSource, 'Piezo'), 'tap onset', 'press');
legend(ax, [hTap hPul hPO hTO], 'Location', 'northeastoutside', 'Box', 'off');
end


% ============================================================================
function drawAsynchronyTime(ax, R)
% Asynchrony (tap - onset, ms) vs time in the trial. Black: the tap paired
% with each onset (its closest tap), plotted at the onset time. Grey x: other
% taps in the same onset window (extra taps), which the interval analyses drop.
pT   = R.pulseTimes;
asyn = 1e3 * R.pulseAsyn;

% extra taps = taps whose nearest onset already has a closer tap
ok    = ~isnan(R.tapPulse);
kept  = false(size(R.tapTime));
kept(ok) = abs(R.tapAsyn(ok) - R.pulseAsyn(R.tapPulse(ok))) < 1e-9;
extra = ok & ~kept;

hold(ax, 'on');
yline(ax, 0, 'Color', [0.20 0.40 0.80], 'LineWidth', 1);
if R.silentFrom > 0                                % pacer silent from here on
    xline(ax, (pT(R.silentFrom - 1) + pT(R.silentFrom))/2, '--', 'pacer silent', ...
          'Color', [0.45 0.45 0.45], 'LabelVerticalAlignment', 'bottom', 'FontSize', 8);
end
hA = plot(ax, pT, asyn, '.-', 'Color', [0.15 0.15 0.15], 'MarkerSize', 8, 'LineWidth', 0.5);
hs = hA; hA.DisplayName = 'paired tap';
if any(extra)
    hE = plot(ax, pT(R.tapPulse(extra)), 1e3*R.tapAsyn(extra), 'x', ...
              'Color', [0.55 0.55 0.55], 'MarkerSize', 6, 'LineWidth', 1);
    hE.DisplayName = sprintf('extra tap (%d)', nnz(extra));
    hs = [hs hE];
end
hold(ax, 'off');

yMax = max(abs([asyn; 1e3*R.tapAsyn(ok); 1]), [], 'omitnan');
ylim(ax, 1.08 * [-yMax, yMax]);                    % symmetric, nothing clipped
ylabel(ax, 'asynchrony (ms)');
title(ax, sprintf('Tap asynchrony re: onset  (mean %.0f ms, SD %.0f ms;  negative = tap early)', ...
      mean(asyn, 'omitnan'), std(asyn, 'omitnan')));
grid(ax, 'on');
legend(ax, hs, 'Location', 'northeastoutside', 'Box', 'off');
end


% ============================================================================
function drawIoiTime(ax, R)
% Measured metronome IOI (ms) vs time in the trial, each interval plotted at
% its midpoint between the two onsets.
p    = R.pulseTimes;
tMid = (p(1:end-1) + p(2:end)) / 2;

hold(ax, 'on');
h = plot(ax, tMid, 1e3*R.ioi, '-', 'Color', [0.20 0.40 0.80], 'LineWidth', 1.5);
h.DisplayName = 'IOI (metronome)';
ttl = sprintf('Metronome inter-onset interval  (%.0f-%.0f ms)', 1e3*min(R.ioi), 1e3*max(R.ioi));

% distractor intervals (logged onsets on the recording clock), also at
% each interval's midpoint
if isfield(R, 'distractorTimes') && numel(R.distractorTimes) > 1
    d  = R.distractorTimes(:);
    hD = plot(ax, (d(1:end-1) + d(2:end))/2, 1e3*diff(d), '-', ...
              'Color', [0.85 0.45 0.15], 'LineWidth', 1.5);
    hD.DisplayName = 'distractor interval';
    h  = [h hD];
    ttl = 'Metronome and distractor inter-onset intervals';
end

% tap-evoked sound intervals (from the -Feedback.wav), at each midpoint
if isfield(R, 'feedbackTimes') && numel(R.feedbackTimes) > 1
    f  = R.feedbackTimes(:);
    hF = plot(ax, (f(1:end-1) + f(2:end))/2, 1e3*diff(f), '.', ...
              'Color', [0.30 0.65 0.35], 'MarkerSize', 8);
    hF.DisplayName = 'tap-evoked sound interval';
    h  = [h hF];
    ttl = sprintf('%s  (tap-evoked sound %.0f ms after tap, median)', ttl, ...
                  1e3*median(R.feedbackLatency, 'omitnan'));
end
hold(ax, 'off');

ylabel(ax, 'IOI (ms)');
title(ax, ttl);
grid(ax, 'on');
legend(ax, h, 'Location', 'northeastoutside', 'Box', 'off');
end


% ============================================================================
function drawDynamicRaster(ax, R)
% One row per metronome onset; each tap plotted relative to its nearest onset.

nP   = numel(R.pulseTimes);
orng = [0.85 0.55 0.25];

% each tap is shown once, in the row of its nearest onset, so the window
% only needs to reach the midpoints to the neighbouring onsets
near = logical(R.rasterNearest);
xlo = -max(R.prevGap)/2; xhi = max(R.nextGap)/2;
pad = 0.04 * (xhi - xlo);
xl  = [xlo - pad, xhi + pad];

hold(ax, 'on');

% the onset itself
xline(ax, 0, 'Color', orng, 'LineWidth', 1.25);

% distractor onset
yLead = R.leadPulses + 0.5;
if R.leadPulses > 0 && yLead < nP + 0.5
    yline(ax, yLead, 'Color', orng, 'LineWidth', 1.25, 'LineStyle', '--');
    text(ax, xl(2), yLead, ' distractor on ', 'Color', [0.70 0.42 0.18], ...
        'VerticalAlignment', 'bottom', 'HorizontalAlignment', 'right', 'FontSize', 8);
end

% pacer silent tail
if R.silentFrom > 0
    ySil = R.silentFrom - 0.5;
    yline(ax, ySil, 'Color', [0.45 0.45 0.45], 'LineWidth', 1.25, 'LineStyle', '--');
    text(ax, xl(2), ySil, ' pacer silent ', 'Color', [0.35 0.35 0.35], ...
        'VerticalAlignment', 'bottom', 'HorizontalAlignment', 'right', 'FontSize', 8);
end

% taps, each in the row of its nearest onset
scatter(ax, R.rasterX(near), R.rasterRow(near), 14, 's', 'filled', ...
        'MarkerFaceColor', [0.15 0.15 0.15]);

hold(ax, 'off');

ylim(ax, [0.5, nP + 0.5]);         % onset 1 at bottom, time upward
xlim(ax, xl);
xlabel(ax, 'tap time re: metronome onset (s)');
ylabel(ax, 'metronome onset #');
title(ax, sprintf('Tap raster (aligned to each onset), mean asyn %.0f ms', ...
      1e3*mean(R.pulseAsyn, 'omitnan')));
grid(ax, 'on');
end


% ============================================================================
function drawPatternRaster(ax, R)
% One row per pattern repeat; every folded tap plotted at its time-re-repeat.

nC  = R.nCycles;
ok  = ~isnan(R.tapWrapX);
xv  = R.tapWrapX(ok);
yv  = R.tapRepeat(ok);

if isempty(xv)
    xlo = -0.15*R.patternPeriod; xhi = R.patternPeriod;
else
    xlo = min([xv; -0.05*R.patternPeriod]);
    xhi = max([xv;  R.patternPeriod]);
end
pad = 0.05 * max(xhi - xlo, eps);
xl  = [xlo - pad, xhi + pad];

hold(ax, 'on');
for k = 1:numel(R.refPos)
    xline(ax, R.refPos(k), 'Color', [0.85 0.55 0.25], 'LineWidth', 1);
end
xline(ax, R.patternPeriod, 'Color', [0.85 0.55 0.25], 'LineWidth', 1, 'LineStyle', ':');

yLead = R.leadCycles + 0.5;
if yLead > 0.5 && yLead < nC + 0.5
    yline(ax, yLead, 'Color', [0.85 0.55 0.25], 'LineWidth', 1.25, 'LineStyle', '--');
    text(ax, xl(2), yLead, ' distractor on ', 'Color', [0.70 0.42 0.18], ...
        'VerticalAlignment', 'bottom', 'HorizontalAlignment', 'right', 'FontSize', 8);
end

scatter(ax, xv, yv, 28, 's', 'filled', 'MarkerFaceColor', [0.15 0.15 0.15]);
hold(ax, 'off');

ylim(ax, [0.5, nC + 0.5]);
xlim(ax, xl);
xlabel(ax, 'tap time re: repeat onset (s)');
ylabel(ax, 'pattern repeat #');
title(ax, 'Tap raster (folded by pattern repeat)');
grid(ax, 'on');
end


% ============================================================================
function h = drawEventLines(ax, times, yspan, colr, style)
% Draw a set of vertical lines as a single NaN-separated line object.
times = times(:).';
if isempty(times)
    h = plot(ax, NaN, NaN, style, 'Color', colr);
    return;
end
x = reshape([times; times; nan(1, numel(times))], [], 1);
y = repmat([yspan(1); yspan(2); NaN], numel(times), 1);
h = plot(ax, x, y, style, 'Color', colr);
end


% ============================================================================
function [fb, lat] = feedbackSoundTimes(fbFile, tap, fs, tapTime, logStem)
% Tap-evoked sound onsets (s) on the main recording's clock.
% <stem>-Feedback.wav: ch1 = tap sensor (again), ch2 = tap-evoked sound
% markers. The two recordings start at slightly different times (~20 ms).
% With the run's logs (<logStem>.packets.csv and <logStem>-Feedback.packets.csv,
% the C462.Tapping engine and Carter's HTS), each marker goes from the Feedback
% WAV to PC time by that capture's packet table and on to this WAV by this one's
% (tapping.packetClockMap): exact for presses as well as taps, to ~0.1 ms between
% the cards. Without them (older files), the offset is found by cross-correlating
% the two tap channels, which needs the piezo on both cards.
% lat = each sound minus the tap before it (s).
fb = zeros(0, 1); lat = zeros(0, 1);
if ~isfile(fbFile), return; end
[y, fsF] = audioread(fbFile);
if size(y, 2) < 2 || fsF ~= fs
    warning('analyzeTappingTrial:feedbackWav', ...
        'Skipping %s: expected 2 channels at %d Hz.', fbFile, fs);
    return;
end
fbF = sort(hts.detectAudioPulses(y(:, 2), 'Fs', fs));   % on the Feedback WAV (s)
fbF = fbF(:);

dataPackets = [logStem '.packets.csv'];
fbPackets   = [logStem '-Feedback.packets.csv'];
if isfile(dataPackets) && isfile(fbPackets)
    MF = tapping.packetClockMap(fbPackets);
    MD = tapping.packetClockMap(dataPackets);
    fb = MD.sample(MF.us(fbF * fs)) / fs;
    fb = fb(~isnan(fb));
    how = 'packet tables';
else
    n = min(numel(tap), size(y, 1));
    a = tap(1:n)    - mean(tap(1:n));
    b = y(1:n, 1)   - mean(y(1:n, 1));
    [c, lags] = xcorr(a, b, round(0.5 * fs));
    [~, i] = max(c);
    shift = lags(i) / fs;                        % main time = feedback-wav time + shift
    fb = fbF + shift;
    how = sprintf('cross-correlation, offset %.1f ms', 1e3*shift);
end

k   = discretize(fb, [tapTime(:); inf]);          % index of the tap before each sound
lat = nan(size(fb));
lat(~isnan(k)) = fb(~isnan(k)) - tapTime(k(~isnan(k)));
fprintf(['[feedback] %d tap-evoked sounds for %d taps (aligned by %s); ', ...
         'sound - previous tap: median %.0f ms, IQR %.0f-%.0f ms.\n'], ...
    numel(fb), numel(tapTime), how, 1e3*median(lat, 'omitnan'), ...
    1e3*prctile(lat, 25), 1e3*prctile(lat, 75));
end


% ============================================================================
function d = alignedDistractorTimes(J, p)
% Distractor onset times (s) on the recording's clock, from the json logs.
% Log time = blockNumber*blockSize/48000 + offset, blockSize being Unity's DSP
% buffer (1024 on the lab rig; another machine's audio settings can differ, and
% the files don't record it). The log clock can start before the recording
% (Run979: 7.79 s earlier), so the block size and the shift are found together
% by lining up the pacerLog with the detected pulses p, and applied to the
% distractorLog. Returns [] if there is no distractor log.
fsLog = 48000;
blockSizes = [1024 512 256 2048 4096];          % the lab's first: it wins a tie
d = zeros(0, 1);
if ~isfield(J, 'distractorLog') || ~isstruct(J.distractorLog) || ...
        ~isfield(J.distractorLog, 'blockNumber') || isempty(J.distractorLog.blockNumber)
    return;
end
if ~isfield(J, 'pacerLog') || ~isstruct(J.pacerLog) || isempty(J.pacerLog.blockNumber) || isempty(p)
    warning('alignedDistractorTimes:noPacerLog', ...
        'No pacerLog (or no pulses); distractor times are left on the log clock (1024-sample blocks assumed).');
    d = sort(J.distractorLog.blockNumber(:) * 1024 / fsLog + J.distractorLog.offset(:));
    return;
end
p = sort(p(:));
mids = [-inf; (p(1:end-1) + p(2:end))/2; inf];
best = -1; shift = 0; blockSize = blockSizes(1); nL = numel(J.pacerLog.blockNumber);
for bs = blockSizes
    L = sort(J.pacerLog.blockNumber(:) * bs / fsLog + J.pacerLog.offset(:));
    % candidate shifts pair one of the first few logged onsets with one of the
    % first few detected pulses (robust to a missed first pulse); keep the one
    % that lines up the most pulses within 5 ms
    m = min([3, numel(L), numel(p)]);
    cand = reshape(p(1:m) - L(1:m).', [], 1);
    for c = cand.'
        j = discretize(L + c, mids);
        ok = ~isnan(j);
        hits = nnz(abs(L(ok) + c - p(j(ok))) < 0.005);
        if hits > best, best = hits; shift = c; blockSize = bs; end
    end
end
if best < 0.9 * nL
    warning('alignedDistractorTimes:align', ...
        'Only %d of %d logged pacer onsets matched detected pulses; distractor timing may be off.', ...
        best, nL);
end
if blockSize ~= 1024
    fprintf('[distractor] DSP blocks of %d samples (from the pacer log).\n', blockSize);
end
d = sort(J.distractorLog.blockNumber(:) * blockSize / fsLog + J.distractorLog.offset(:)) + shift;
end


% ============================================================================
function drawAsynchronyHistogram(ax, R)
% Asynchrony (tap re its nearest onset) histogram, for taps without a piezo
% template: controller presses, or piezo taps as the engine detected them.
p = R.pulseTimes; t = R.tapTime;
if isempty(t) || isempty(p)
    text(ax, 0.5, 0.5, 'no taps', 'HorizontalAlignment', 'center', 'Units', 'normalized');
    axis(ax, 'off');
    return;
end
k = interp1(p, 1:numel(p), t, 'nearest', 'extrap');
a = 1e3 * (t - p(k));                            % ms; <0 = tap early
% about 25 bins across the data, at a 1/2/5 x 10^k ms width; solid bars, no
% edges (white edges swamp narrow bars, and histogram fills at 60% by default)
w = niceBinWidth(max(a) - min(a));
edges = (floor(min(a)/w) - 1) * w : w : (ceil(max(a)/w) + 1) * w;
histogram(ax, a, edges, 'FaceColor', [0.25 0.35 0.65], 'FaceAlpha', 1, 'EdgeColor', 'none');
xline(ax, 0, 'Color', [0.85 0.55 0.25], 'LineWidth', 1);
xline(ax, median(a), '--', 'Color', [0.15 0.15 0.15]);
xlabel(ax, 'asynchrony, tap re nearest onset (ms)');
ylabel(ax, 'count');
if strcmp(R.tapSource, 'Controller')
    src = sprintf('Controller presses (%s)', ternary(R.controllerOffsetMs == 0, 'registration', ...
        sprintf('+%.2f ms calibration offset', R.controllerOffsetMs)));
    if isstruct(R.controller) && isfield(R.controller, 'vendorId') && ~isempty(R.controller.vendorId)
        src = sprintf('%s, VID %s PID %s', src, R.controller.vendorId, R.controller.productId);
    end
else
    src = 'Piezo taps (as the HTS detected them)';
end
title(ax, {sprintf('Asynchrony: median %.1f ms, SD %.1f ms', median(a), std(a)), src});
grid(ax, 'on');
end


% ============================================================================
function w = niceBinWidth(range)
% A histogram bin width (ms) giving about 25 bins over range: 1, 2 or 5 x 10^k.
raw = max(range, 1) / 25;
p = 10^floor(log10(raw));
steps = [1 2 5 10] * p;
w = steps(find(steps >= raw, 1));
end


% ============================================================================
function v = getStructField(st, name)
% A struct field, or [] if missing.
if isfield(st, name), v = st.(name); else, v = []; end
end


% ============================================================================
function v = getNumericField(st, name)
% Numeric column vector from a struct field; empty if missing or empty.
if isfield(st, name) && ~isempty(st.(name))
    v = double(st.(name)(:));
else
    v = zeros(0, 1);
end
end


% ============================================================================
function out = ternary(cond, a, b)
if cond, out = a; else, out = b; end
end

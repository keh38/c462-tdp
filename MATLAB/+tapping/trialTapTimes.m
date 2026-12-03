function T = trialTapTimes(jsonFile, s, fs, opts)
% TRIALTAPTIMES -- a tapping trial's taps, in seconds on its data WAV, from whichever tap source it used
%
%   T = tapping.trialTapTimes(jsonFile, s, fs, opts)
%
%  jsonFile  the trial's JSON (<run>-TrialNNN.json); s its jsondecode; fs the data WAV's rate.
%  opts      struct, all fields optional:
%    TapSource         "auto" (the trial's tapSource; Piezo if the file predates it) | "piezo" | "controller"
%    PiezoTaps         "engine" (the HTS's live detections, s.taps) | "none" (the caller detects them itself)
%    ControllerOffset  "none" (switch registration, the convention) | "calibration" (+ tapTiming.dataOffsetMs,
%                      the median press-to-piezo-dip offset the controller calibration measured)
%
%  Controller presses come from the run's logs: <run>-logs\<trial>.taps.csv (press_us, the PC time XInput
%  reported each press) placed on the data WAV by the capture's own packet table (<trial>.packets.csv,
%  tapping.packetClockMap), as the HTS's calibration places them. If the logs aren't there, the engine's live map
%  (s.taps(k).Sample) is used instead, with a warning; it agrees to within a few samples once the capture
%  has run a few packets.
%
%  T fields: source ('Piezo' | 'Controller'), from ('logs' | 'engine' | 'none'), time (s, sorted, column),
%  amplitude (piezo trough depth re baseline; NaN for presses), readGapUs (presses: the reader's gap before
%  each, the most its stamp can be late by; NaN for piezo), offsetMs (applied to presses), note (text).

if nargin < 4, opts = struct(); end
tapSourceOpt = lower(char(getOpt(opts, 'TapSource', "auto")));
piezoOpt     = lower(char(getOpt(opts, 'PiezoTaps', "none")));
offsetOpt    = lower(char(getOpt(opts, 'ControllerOffset', "none")));

T = struct('source', 'Piezo', 'from', 'none', 'time', zeros(0, 1), 'amplitude', zeros(0, 1), ...
           'readGapUs', zeros(0, 1), 'offsetMs', 0, 'note', '');

switch tapSourceOpt
    case 'auto'
        if isfield(s, 'tapSource') && strcmpi(char(s.tapSource), 'Controller')
            T.source = 'Controller';
        end
    case 'controller', T.source = 'Controller';
    case 'piezo',      T.source = 'Piezo';
    otherwise, error('trialTapTimes:option', 'TapSource must be auto, piezo or controller.');
end

if strcmp(T.source, 'Piezo')
    if strcmp(piezoOpt, 'engine')
        [smp, amp] = engineTaps(s);
        keep = smp >= 0;
        [T.time, order] = sort(smp(keep) / fs);
        amp = amp(keep);
        T.amplitude = amp(order);
        T.readGapUs = nan(size(T.time));
        T.from = 'engine';
        T.note = 'piezo taps as the HTS detected them (Stimulus card, baseline threshold)';
    end
    return;
end

% ---- controller: the logs, or the engine's live map ----------------------------------------
[pth, stem] = fileparts(char(jsonFile));
runStem = regexprep(stem, '-(Trial\d+|Setup)$', '');
logs = fullfile(pth, [runStem '-logs']);
tapsCsv = fullfile(logs, [stem '.taps.csv']);
packetsCsv = fullfile(logs, [stem '.packets.csv']);

if isfile(tapsCsv) && isfile(packetsCsv)
    P = readCsv(tapsCsv);
    if ~isfield(P, 'press_us')
        error('trialTapTimes:presses', '%s holds no presses (press_us); is this a piezo run?', tapsCsv);
    end
    M = tapping.packetClockMap(packetsCsv);
    smp = M.sample(P.press_us(:));
    gap = getField(P, 'read_gap_us', nan(size(smp)));
    if any(isnan(smp))
        warning('trialTapTimes:gap', '%d press(es) fall in a gap left by a time-base step and are dropped.', nnz(isnan(smp)));
    end
    keep = ~isnan(smp);
    T.from = 'logs';
    T.note = sprintf('presses from %s, placed by the capture''s packet table', [stem '.taps.csv']);
    if ~isempty(M.steps)
        T.note = sprintf('%s (%d time-base step(s))', T.note, size(M.steps, 1));
    end
elseif isfield(s, 'taps') && ~isempty(s.taps)
    warning('trialTapTimes:logs', 'No %s or %s: using the engine''s live map of the presses.', tapsCsv, packetsCsv);
    smp = [s.taps.Sample]';
    gap = [s.taps.ReadGapUs]';
    keep = smp >= 0;
    T.from = 'engine';
    T.note = 'presses placed by the engine''s live map (no logs found)';
else
    error('trialTapTimes:none', 'No controller presses for %s: neither %s nor taps in the trial file.', stem, tapsCsv);
end

offsetMs = 0;
if strcmp(offsetOpt, 'calibration')
    if isfield(s, 'tapTiming') && isfield(s.tapTiming, 'dataOffsetMs') && ~isempty(s.tapTiming.dataOffsetMs)
        offsetMs = double(s.tapTiming.dataOffsetMs);
    else
        warning('trialTapTimes:offset', 'The trial file has no tapTiming.dataOffsetMs; presses left at switch registration.');
    end
elseif ~strcmp(offsetOpt, 'none')
    error('trialTapTimes:option', 'ControllerOffset must be none or calibration.');
end

[T.time, order] = sort(smp(keep) / fs + offsetMs / 1000);
gap = gap(keep);
T.readGapUs = gap(order);
T.amplitude = nan(size(T.time));
T.offsetMs = offsetMs;
end


% The engine's piezo detections: the trial's taps when its source was the piezo; otherwise (a controller
% trial) the Stimulus capture's own log, which keeps every piezo tap whatever the source.
function [smp, amp] = engineTaps(s)
piezoTrial = ~isfield(s, 'tapSource') || strcmpi(char(s.tapSource), 'Piezo');
if piezoTrial && isfield(s, 'taps') && ~isempty(s.taps)
    smp = [s.taps.Sample]'; amp = [s.taps.Amplitude]';
elseif isfield(s, 'capture') && isstruct(s.capture) && isfield(s.capture, 'tapSample')
    smp = double(s.capture.tapSample(:)); amp = double(s.capture.tapAmplitude(:));
else
    error('trialTapTimes:engine', 'The trial file has no engine taps (it predates the C462.Tapping engine).');
end
end


function v = getOpt(opts, name, default)
if isfield(opts, name) && ~isempty(opts.(name)), v = opts.(name); else, v = default; end
end


function v = getField(s, name, default)
if isfield(s, name), v = s.(name)(:); else, v = default; end
end


function T = readCsv(path)
fid = fopen(path, 'r');
if fid < 0, error('trialTapTimes:file', 'Cannot open %s', path); end
c = onCleanup(@() fclose(fid));
names = strsplit(strtrim(fgetl(fid)), ',');
data = textscan(fid, repmat('%f', 1, numel(names)), 'Delimiter', ',', 'CollectOutput', true);
data = data{1};
T = struct();
for k = 1:numel(names)
    T.(names{k}) = data(:, k);
end
end

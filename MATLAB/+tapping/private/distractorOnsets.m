function [onsets, intervals] = distractorOnsets(distIv, pacerIv, startMs)
%DISTRACTORONSETS  The distractor as the HTS plays it: looped over the pacer.
%   [onsets, intervals] = distractorOnsets(distIv, pacerIv, startMs)
%
%   DISTIV   DistractorIntervals as authored (ms). Empty = no distractor.
%   PACERIV  PacerIntervals (ms). The pacer defines the trial: it ends at
%            sum(PacerIntervals).
%   STARTMS  LeadIn + Offset: the distractor's first onset (ms).
%
%   ONSETS     onset times (ms, trial clock) of every distractor element that
%              starts before the pacer ends, in order.
%   INTERVALS  the interval following each of those elements: DISTIV looped
%              (or truncated) to the same length.
%
%   This is the one place the loop/truncate rule lives for the authoring side;
%   validateTrialList and previewTrial both use it. DistractorSilentTail counts
%   these elements (the last DistractorSilentTail of them are silent).
%
%   It mirrors TappingPatternGenerator.LoopOverPacer in the HTS and the Game,
%   with one difference: the HTS counts in output samples, rounding each
%   interval on its own, while this counts exact milliseconds. They can
%   disagree only about an element that starts within about a millisecond of
%   the pacer's end.

    distIv  = double(distIv(:))';
    pacerIv = double(pacerIv(:))';
    onsets = [];  intervals = [];
    M = numel(distIv);
    if M == 0 || isempty(pacerIv), return; end
    if ~all(isfinite(distIv)) || any(distIv <= 0) || ~isfinite(startMs)
        return   % malformed: validateTrialList reports it; nothing sensible to loop
    end

    totalDur = sum(pacerIv);
    n = max(0, ceil((totalDur - startMs) / min(distIv)));   % upper bound on elements
    onsets = zeros(1, n);  intervals = zeros(1, n);
    t = startMs;  j = 0;
    while t < totalDur
        iv = distIv(mod(j, M) + 1);
        j = j + 1;
        onsets(j) = t;
        intervals(j) = iv;
        t = t + iv;
    end
    onsets = onsets(1:j);  intervals = intervals(1:j);
end

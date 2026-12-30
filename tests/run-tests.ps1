# Checks the cut-off detection and the send/wait decision on made-up transcripts.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
. (Join-Path $PSScriptRoot '..\LimitResumer.ps1') -Library

$dir = Join-Path ([IO.Path]::GetTempPath()) ("limit-resumer-tests-" + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory $dir)
$script:failed = 0

function Check([string]$Name, $Got, $Want) {
    if ("$Got" -ceq "$Want") { "ok    $Name" } else { $script:failed++; "FAIL  $Name (got '$Got', wanted '$Want')" }
}
function Last([string[]]$Lines) {
    $f = Join-Path $dir 'chat.jsonl'
    [IO.File]::WriteAllText($f, ($Lines -join "`n") + "`n")
    Get-LastEvent $f
}

$reset = 1798158000
$limit = '{"isSidechain":false,"type":"assistant","timestamp":"T1","isApiErrorMessage":true,"apiError":"usage_limit_reached","apiErrorParams":{"rate_limit_info":{"resetsAt":' + $reset + ',"rateLimitType":"five_hour"}},"message":{"role":"assistant","content":[{"type":"text","text":"You have hit your limit"}]}}'
$week = $limit.Replace('five_hour', 'seven_day').Replace("$reset", '1798628400')
$reply = '{"isSidechain":false,"type":"assistant","timestamp":"T2","message":{"role":"assistant","content":[{"type":"text","text":"Done"}]}}'
$subReply = $reply.Replace('"isSidechain":false', '"isSidechain":true')
$otherError = '{"isSidechain":false,"type":"assistant","isApiErrorMessage":true,"apiError":"server_error","message":{"content":[]}}'
$person = '{"isSidechain":false,"type":"user","promptSource":"sdk","timestamp":"T3","message":{"role":"user","content":"hi"}}'
$notice = '{"isSidechain":false,"type":"user","promptSource":"system","message":{"role":"user","content":"<task-notification>"}}'
$quote = '{"isSidechain":false,"type":"user","message":{"content":[{"type":"tool_result","content":"\"type\":\"assistant\" usage_limit_reached"}]},"toolUseResult":{"type":"assistant","apiError":"usage_limit_reached"}}'
$noise = '{"type":"last-prompt"}', '{"type":"cost-state"}', '{"type":"queue-operation"}'

Check 'cut off at the end' (Last (@($reply, $limit) + $noise)).Kind 'limit'
Check 'reset time is read exactly' (Last @($limit)).ResetsAt ([DateTimeOffset]::FromUnixTimeSeconds($reset).LocalDateTime)
Check 'newest cut-off wins' (Last @($limit, $person, $week)).LimitType 'seven_day'
Check 'answered since' (Last @($limit, $person, $reply)).Kind 'reply'
Check 'someone wrote since' (Last @($limit, $person)).Kind 'prompt'
Check 'background notice does not count as resumed' (Last @($limit, $notice)).Kind 'limit'
Check 'subagent reply does not count as resumed' (Last @($limit, $subReply)).Kind 'limit'
Check 'other errors are skipped' (Last @($limit, $otherError)).Kind 'limit'
Check 'limit words inside tool output are ignored' (Last @($reply, $quote)).Kind 'reply'
Check 'half-written last line is ignored' (Last @($limit, '{"type":"assistant","mess')).Kind 'limit'
Check 'empty chat' (Last @('')).Kind 'none'
$long = '{"type":"api-request-blob","x":"' + ('a' * 3MB) + '"}'
Check 'cut-off hidden behind a 3 MB line' (Last @($limit, $long)).Kind 'limit'

$s = Read-Settings; $s.delaySeconds = 20; $s.maxLateHours = 12
$chat = [pscustomobject]@{ Id = 'local_x'; Title = 'x'; Event = (Last @($limit)) }
$at = $chat.Event.ResetsAt
$key = "local_x|$($at.Ticks)"
Check 'before the reset' (Get-Decision $chat $s @{} $at.AddSeconds(-1)) 'wait'
Check 'inside the delay' (Get-Decision $chat $s @{} $at.AddSeconds(19)) 'wait'
Check 'after the delay' (Get-Decision $chat $s @{} $at.AddSeconds(20)) 'send'
Check 'long ago' (Get-Decision $chat $s @{} $at.AddHours(13)) 'old'
Check 'pause between tries' (Get-Decision $chat $s @{ $key = @{ Count = 1; NextAt = $at.AddMinutes(5) } } $at.AddMinutes(4)) 'wait'
Check 'tries again' (Get-Decision $chat $s @{ $key = @{ Count = 1; NextAt = $at.AddMinutes(5) } } $at.AddMinutes(6)) 'send'
Check 'gives up after three' (Get-Decision $chat $s @{ $key = @{ Count = 3; NextAt = $at } } $at.AddMinutes(6)) 'gaveup'
$fine = [pscustomobject]@{ Id = 'local_x'; Title = 'x'; Event = (Last @($reply)) }
Check 'a chat that was not cut off' (Get-Decision $fine $s @{} $at.AddMinutes(1)) 'none'

Check 'status of a chat that was not cut off' (Get-StatusText $fine 'none') 'fine'
Check 'status of a cut-off chat' (Get-StatusText $chat 'wait') "cut off by the 5-hour limit, resets $($at.ToString('ddd h:mm tt'))"

$frame = 'claude-ui://bundle/main_window/index.html'
$open = 'https://claude.ai/epitaxy/local_1a-2b'
Check 'chat page alone' (Test-ShowsChat @($open) 'local_1a-2b') $true
Check 'chat page after the app frame' (Test-ShowsChat @($frame, $open) 'local_1a-2b') $true
Check 'chat page between other pages' (Test-ShowsChat @($frame, $open, 'https://github.com/') 'local_1a-2b') $true
Check 'another chat is open' (Test-ShowsChat @($frame, $open) 'local_9z') $false
Check 'a longer id is not a match' (Test-ShowsChat @($open + 'c') 'local_1a-2b') $false
Check 'only the app frame' (Test-ShowsChat @($frame) 'local_1a-2b') $false

Remove-Item -LiteralPath $dir -Recurse
if ($script:failed) { "$($script:failed) failed"; exit 1 }
'all passed'

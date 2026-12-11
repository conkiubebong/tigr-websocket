# Regenerates decode_cases.txt: `name role hex` where role S = server reading client
# frames (masked with key 01 02 03 04) and C = client reading server frames (unmasked).
param([string]$Out = (Join-Path $PSScriptRoot 'decode_cases.txt'))
$key = @(1,2,3,4)
function Hex([byte[]]$b) { ($b | ForEach-Object { $_.ToString('x2') }) -join '' }
function Fr([bool]$fin, [int]$op, [byte[]]$p, [bool]$mask = $true, [int]$rsv = 0, [int]$lenform = 0) {
  $o = New-Object System.Collections.Generic.List[byte]
  $b0 = $op -bor ($rsv -shl 4); if ($fin) { $b0 = $b0 -bor 0x80 }
  $o.Add([byte]$b0)
  $m = 0; if ($mask) { $m = 0x80 }
  $n = $p.Length
  if ($lenform -eq 2 -or ($lenform -eq 0 -and $n -ge 126 -and $n -lt 65536)) { $o.Add([byte]($m -bor 126)); $o.Add([byte]($n -shr 8)); $o.Add([byte]($n -band 255)) }
  elseif ($lenform -eq 8 -or $n -ge 65536) { $o.Add([byte]($m -bor 127)); for ($s = 56; $s -ge 0; $s -= 8) { $o.Add([byte](([long]$n -shr $s) -band 255)) } }
  else { $o.Add([byte]($m -bor $n)) }
  if ($mask) { $o.AddRange([byte[]]$key); for ($i = 0; $i -lt $n; $i++) { $o.Add([byte]($p[$i] -bxor $key[$i % 4])) } } else { $o.AddRange($p) }
  return ,$o.ToArray()
}
function S([string]$t) { [Text.Encoding]::ASCII.GetBytes($t) }
function Cl([int]$code, [byte[]]$reason = @()) { [byte[]](@([byte]($code -shr 8), [byte]($code -band 255)) + $reason) }
$c = New-Object System.Collections.Generic.List[string]
function Add([string]$name, [string]$role, $frames) { $c.Add("$name $role " + (($frames | ForEach-Object { Hex $_ }) -join '')) }
$big = [byte[]](0..299 | ForEach-Object { ($_ * 7 + 3) -band 255 })
$huge = [byte[]](0..65535 | ForEach-Object { ($_ * 7 + 3) -band 255 })
Add 's_text_hello' S @(,(Fr $true 1 (S 'hello')))
Add 's_text_empty' S @(,(Fr $true 1 @()))
Add 's_binary_300' S @(,(Fr $true 2 $big))
Add 's_binary_65536' S @(,(Fr $true 2 $huge))
Add 's_two_messages' S @((Fr $true 1 (S 'a')), (Fr $true 2 (S 'b')))
Add 's_frag_text' S @((Fr $false 1 (S 'hel')), (Fr $true 0 (S 'lo')))
Add 's_frag_three' S @((Fr $false 2 (S 'a')), (Fr $false 0 (S 'b')), (Fr $true 0 (S 'c')))
Add 's_frag_empty_middle' S @((Fr $false 1 (S 'a')), (Fr $false 0 @()), (Fr $true 0 (S 'b')))
Add 's_frag_with_ping' S @((Fr $false 1 (S 'he')), (Fr $true 9 (S 'p')), (Fr $true 0 (S 'llo')))
Add 's_ping_only' S @(,(Fr $true 9 (S 'hi')))
Add 's_unmasked' S @(,(Fr $true 1 (S 'hello') $false))
Add 's_rsv1' S @(,(Fr $true 1 (S 'x') $true 4))
Add 's_rsv2' S @(,(Fr $true 1 (S 'x') $true 2))
Add 's_rsv3' S @(,(Fr $true 1 (S 'x') $true 1))
Add 's_op3' S @(,(Fr $true 3 (S 'x')))
Add 's_op7' S @(,(Fr $true 7 (S 'x')))
Add 's_op11' S @(,(Fr $true 11 (S 'x')))
Add 's_op15' S @(,(Fr $true 15 (S 'x')))
Add 's_ctl_frag' S @(,(Fr $false 9 (S 'x')))
Add 's_ctl_long' S @(,(Fr $true 9 ([byte[]]@(1..126 | ForEach-Object { 65 }))))
Add 's_ctl_125' S @(,(Fr $true 9 ([byte[]]@(1..125 | ForEach-Object { 65 }))))
Add 's_cont_first' S @(,(Fr $true 0 (S 'x')))
Add 's_new_during_frag' S @((Fr $false 1 (S 'a')), (Fr $true 1 (S 'b')))
Add 's_new_binary_during_frag' S @((Fr $false 2 (S 'a')), (Fr $true 2 (S 'b')))
Add 's_utf8_bad_continuation' S @(,(Fr $true 1 ([byte[]](0xC3, 0x28))))
Add 's_utf8_overlong' S @(,(Fr $true 1 ([byte[]](0xC0, 0xAF))))
Add 's_utf8_surrogate' S @(,(Fr $true 1 ([byte[]](0xED, 0xA0, 0x80))))
Add 's_utf8_above_10ffff' S @(,(Fr $true 1 ([byte[]](0xF4, 0x90, 0x80, 0x80))))
Add 's_utf8_truncated' S @(,(Fr $true 1 ([byte[]](0xE2, 0x82))))
Add 's_utf8_emoji' S @(,(Fr $true 1 ([byte[]](0xF0, 0x9F, 0x98, 0x80))))
Add 's_utf8_split_ok' S @((Fr $false 1 ([byte[]](0xE2, 0x82))), (Fr $true 0 ([byte[]](0xAC))))
Add 's_utf8_split_bad' S @((Fr $false 1 ([byte[]](0xE2, 0x82))), (Fr $true 0 ([byte[]](0x28))))
Add 's_utf8_binary_ignored' S @(,(Fr $true 2 ([byte[]](0xFF, 0xFE))))
Add 's_close_1000_bye' S @(,(Fr $true 8 (Cl 1000 (S 'bye'))))
Add 's_close_empty' S @(,(Fr $true 8 @()))
Add 's_close_1byte' S @(,(Fr $true 8 ([byte[]](3))))
foreach ($code in 999, 1004, 1005, 1006, 1015, 1016, 2999, 5000) { Add "s_close_$code" S @(,(Fr $true 8 (Cl $code))) }
foreach ($code in 1001, 1002, 1003, 1007, 1008, 1009, 1010, 1011, 1012, 1013, 1014, 3000, 3999, 4000, 4999) { Add "s_close_$code" S @(,(Fr $true 8 (Cl $code))) }
Add 's_close_bad_reason' S @(,(Fr $true 8 (Cl 1000 ([byte[]](0xC3, 0x28)))))
Add 's_len_nonminimal' S @(,(Fr $true 1 (S 'hello') $true 0 2))
Add 's_len_nonminimal8' S @(,(Fr $true 1 (S 'hello') $true 0 8))
Add 's_len64_topbit' S @(,([byte[]](0x81, 0xFF, 0x80, 0, 0, 0, 0, 0, 0, 0) + $key))
Add 's_incomplete_header' S @(,([byte[]](0x81)))
Add 's_incomplete_payload' S @(,([byte[]](0x81, 0x85) + $key + [byte[]](1, 2)))
Add 'c_text_hello' C @(,(Fr $true 1 (S 'hello') $false))
Add 'c_masked' C @(,(Fr $true 1 (S 'hello') $true))
Add 'c_binary_300' C @(,(Fr $true 2 $big $false))
Add 'c_frag' C @((Fr $false 1 (S 'ab') $false), (Fr $true 0 (S 'cd') $false))
Add 'c_close_1001' C @(,(Fr $true 8 (Cl 1001) $false))
Add 'c_rsv1' C @(,(Fr $true 1 (S 'x') $false 4))
[IO.File]::WriteAllText($Out, (($c -join "`n") + "`n"))
"wrote $($c.Count) cases to $Out"


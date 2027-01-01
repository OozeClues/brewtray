' BrewTray toast action handler.
' Invoked by the registered brewtray:// URL protocol:
'   brewtray://view?img=<forward-slash path>     open image in default viewer
'   brewtray://folder?dir=<forward-slash path>   open directory in Explorer
Option Explicit
Dim sh, url, mode, path, fso, f, logPath, re, m, code
Set sh = CreateObject("WScript.Shell")
url = ""
If WScript.Arguments.Count > 0 Then url = WScript.Arguments(0)

Set fso = CreateObject("Scripting.FileSystemObject")
logPath = fso.GetParentFolderName(WScript.ScriptFullName) & "\toast_handler.log"

mode = ""
path = ""
If InStr(url, "brewtray://view?img=") > 0 Then
    mode = "view"
    path = Mid(url, InStr(url, "brewtray://view?img=") + Len("brewtray://view?img="))
ElseIf InStr(url, "brewtray://folder?dir=") > 0 Then
    mode = "folder"
    path = Mid(url, InStr(url, "brewtray://folder?dir=") + Len("brewtray://folder?dir="))
End If

' percent-decode %XX sequences
Set re = New RegExp
re.Global = True
re.Pattern = "%(..)"
For Each m In re.Execute(path)
    code = CLng("&H" & m.SubMatches(0))
    path = Replace(path, "%" & m.SubMatches(0), Chr(code))
Next

On Error Resume Next
Set f = fso.OpenTextFile(logPath, 8, True)
f.WriteLine Now & " " & mode & " " & path
f.Close
On Error GoTo 0

If mode = "view" And path <> "" Then
    sh.Run """" & path & """", 1, False
End If
If mode = "folder" And path <> "" Then
    sh.Run "explorer.exe """ & path & """", 1, False
End If
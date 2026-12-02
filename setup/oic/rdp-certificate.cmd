@echo off
rem Remote Desktop certificate signed with SHA-256, made on each instance.
rem
rem Run by Cloudbase-Init (LocalScriptsPlugin, after the hostname and the
rem password). The certificate that Windows Server 2008 R2 makes for Remote
rem Desktop is signed with SHA-1, and its TLS 1.2 stack resets the connection
rem of any client that does not accept SHA-1 signatures: OpenSSL 3 at its
rem default security level (FreeRDP, Remmina on current Linux) cannot connect.
rem A new key pair is made here, on the instance, so no two instances share
rem one and the image holds none. Once done, later boots leave it alone.
setlocal
set LOG=%windir%\Temp\oic-rdp-certificate.log
set RDPTCP=HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp
reg query "%RDPTCP%" /v SSLCertificateSHA1Hash >nul 2>&1 && exit /b 0

set INF=%windir%\Temp\oic-rdp-certificate.inf
(
  echo [NewRequest]
  echo Subject="CN=%COMPUTERNAME%"
  echo KeyLength=2048
  echo KeySpec=1
  echo KeyUsage=0x30
  echo MachineKeySet=TRUE
  echo Exportable=FALSE
  echo ProviderName="Microsoft Enhanced RSA and AES Cryptographic Provider"
  echo ProviderType=24
  echo HashAlgorithm=sha256
  echo RequestType=Cert
  echo ValidityPeriod=Years
  echo ValidityPeriodUnits=10
  echo [EnhancedKeyUsageExtension]
  echo OID=1.3.6.1.5.5.7.3.1
) > "%INF%"
certreq -new -q "%INF%" "%windir%\Temp\oic-rdp-certificate.req" > "%LOG%" 2>&1 || exit /b 1

rem The newest certificate for this name in the machine store.
set HASH=
for /f "tokens=2 delims=:" %%h in ('certutil -store My "%COMPUTERNAME%" ^| findstr /c:"Cert Hash(sha1)"') do set HASH=%%h
if not defined HASH (echo no certificate found>> "%LOG%" & exit /b 1)
set HASH=%HASH: =%
echo certificate %HASH%>> "%LOG%"

rem Remote Desktop runs as NETWORK SERVICE: it must read the private key.
certutil -repairstore My %HASH% "D:PAI(A;;GA;;;BA)(A;;GA;;;SY)(A;;GR;;;NS)" >> "%LOG%" 2>&1 || exit /b 1
wmic /namespace:\\root\cimv2\TerminalServices PATH Win32_TSGeneralSetting WHERE "TerminalName='RDP-Tcp'" SET SSLCertificateSHA1Hash="%HASH%" >> "%LOG%" 2>&1 || exit /b 1
reg query "%RDPTCP%" /v SSLCertificateSHA1Hash >> "%LOG%" 2>&1 || exit /b 1
exit /b 0

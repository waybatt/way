# Way Agent (Windows)

Way Agent, Render'daki Way PIN servisine disaridan gelen PIN istegini alir ve MoonlightWeb'in yalnizca localhost'tan erisilebilen API'sini kullanarak PIN uretir. MoonlightWeb admin anahtari bilgisayardan cikmaz; Agent yalnizca olusan PIN'i Render'a yollar.

## Kurulum

1. Bu klasordeki `agent-config.example.json` dosyasini `agent-config.json` olarak kopyalayin.
2. Render Dashboard > way-pin > Environment bolumundeki mevcut `ADMIN_KEY` degerini `agent-config.json` icindeki `agentKey` alanina aynen yazin. Isterseniz Render'da yeni `AGENT_KEY` olusturup kullanabilirsiniz; varsa `AGENT_KEY`, `ADMIN_KEY` yerine gecer.
3. `agent.ps1`, `agent-config.json` ve `start-agent.bat` ayni klasorde olsun.
4. MoonlightWeb bilgisayarda calisirken `start-agent.bat` dosyasina cift tiklayin. Pencere acik kalmali.
5. Way sitesinde PIN olusturmayi deneyin.

MoonlightWeb'in HTTPS portu varsayilan 443'tur. Agent, `%APPDATA%\MoonlightWeb\MoonlightWeb\server.json` icindeki `https_port` degerini otomatik okur; gerekirse config'teki `panelPort` ile elle belirleyebilirsiniz.

## Guvenlik

- Agent sadece `generate_pin` gorevini kabul eder; uzaktan komut calistirma veya keyfi URL proxy'si yoktur.
- MoonlightWeb admin token'i Agent icinde kalir ve Render'a gonderilmez.
- `agent-config.json` gizlidir; GitHub'a yuklemeyin veya kimseyle paylasmayin.

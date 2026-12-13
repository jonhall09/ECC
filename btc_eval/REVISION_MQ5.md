# Revisión de BTC_VolBreakout v2.12 (sin tocar el .mq5; no compilado ni ejecutado aquí)

El .mq5 no está en el repo; se leyó del mensaje.

## Lógica
1. Una vez por barra, con posición cerrada: z = (Close[1]-SMA20)/StdDev20 (iStdDev SMA; creo que es desviación poblacional, N, no N-1: verificar en docs). Volumen = tick volume de la barra 1 / media de las barras 2..51.
2. Señal: z >= 2,5 (compra) o <= -2,5 (venta) con ratio > 1,5. Entrada a mercado en el primer tick que pasa los guardias, dentro de una ventana de 15 min desde la apertura.
3. SL = 1,6 ATR(14, barra 1) fijo al abrir. Trailing: se arma al llegar a +1,6 ATR; SL = mejor precio ∓ 0,25 ATR, nunca peor que la entrada, y solo se mueve si mejora >= 0,15 ATR.
4. Una posición, cooldown 2 barras (en segundos desde el cierre real), máx. 4 señales/día UTC. Lote por riesgo 0,5 % del balance.
5. El resto (guardias Atlas, noticias, consistencia, regla de 3 min, margen) es específico de la prop firm y no aplica en un DEX.

## Hallazgos (por importancia para la decisión)
- A. Volumen: el filtro usa tick volume del bróker. En un DEX no existe; habría que usar volumen del exchange, con otra escala. Los umbrales 1,5x/50 pasan a ser hipótesis nuevas. Yahoo también es distinto (ya lo indicaste).
- B. Filtros de sesión por defecto: Inp_UseHourFilter=true con horas "0,1,16" en hora SERVIDOR, más fines de semana y 20-dic→3-ene. Tu descripción no los menciona. Si se eligieron mirando datos, son sobreajuste potencial; además no se sabe qué UTC son. Las horas malas 0,1,16 y el paso a no operar fines de semana no aplican a un DEX 24/7 sin reevaluar.
- C. Entrada/cooldown real != "apertura de la vela siguiente, 2 velas": la entrada ocurre en el primer tick válido (hasta 15 min tarde) y el cooldown se mide en segundos desde el cierre real; el resultado práctico es entrar entre k+2 y k+3 barras tras el cierre. Mi réplica usa apertura y k+3 (parámetro).
- D. Trailing con ticks (bid/ask) vs. barras OHLC: el orden intra-vela es desconocido. En H1 con trail de 0,25 ATR esto mueve el resultado de forma material; por eso el script da cota optimista y pesimista, no un solo número.
- E. Salida por SL de servidor: el deslizamiento en stops es peor que en entradas y no está en el EA (el coste del backtest debe cubrirlo). En un DEX, el stop puede ser una orden condicional con ejecución distinta (depende del exchange; no lo sé).
- F. Si el estado se pierde tras reinicio, el estado "armed" se reconstruye desde el SL; es una heurística, no exacta (bestPrice = SL+trail, subestima el máximo real).
- G. Rendimiento/robustez menores: HistorySelect(0, ...) completo cada 10 min y tras cada cierre; el contador diario se recalcula solo por barra. No afectan al resultado.
- H. No he detectado error de sintaxis, pero NO está compilado: no puedo asegurarlo. Funciones usadas (CopyTickVolume, OrderCalcMargin, HistorySelect, iStdDev, TimeGMT...) me parecen existentes, pero conviene que MetaEditor lo confirme.
- I. Limitación sobre el "PF 1,18": 327 operaciones y costes de 0,10 %. Con PF cerca de 1 el IC95 será amplio (se mide con bootstrap en el script). PF 0,72 a 0,30 % indica que la ventaja es del orden del coste: el coste real decide todo.

# Criterios de éxito (escritos ANTES de probar; fecha 2026-12-13)

Son PROPUESTAS mías: el usuario debe confirmarlas o cambiarlas antes de ejecutar nada sobre datos.
Cualquier cambio posterior a ver resultados se anota como "enmienda" con fecha y motivo.

## Datos y separación
- Parámetros CONGELADOS (z 2,5; vol 1,5x/50; ATR 14; SL 1,6; trigger 1,6; trail 0,25; paso 0,15; cooldown 2; 4 señales/día). Cero optimización.
- Partes: AJUSTE (70 % inicial) solo para calibrar el modelo de costes y el equivalente del volumen en el exchange. FINAL (30 % último) sellada: `backtest.py` no la muestra sin `--unseal`, y se desella UNA vez.
- Pregunta abierta: si los parámetros se eligieron mirando 2024-12→2026-12, esa ventana ya NO es fuera de muestra. Un tramo verdaderamente nuevo = historial anterior (p. ej. 2019-2024) o datos futuros en papel.
- Todo hallazgo hecho mirando datos = hipótesis hasta repetirlo en datos nuevos.

## Umbrales (sobre FINAL, costes realistas del exchange, neto)
| Métrica | Mínimo para pasar a papel |
|---|---|
| n operaciones | >= 100 (con menos, el IC del PF es demasiado ancho) |
| PF neto | >= 1,25 y límite inferior IC95 bootstrap > 1,0 |
| R medio neto | > 0,10 R |
| Drawdown máx. (riesgo 0,5 %/op, compuesto) | <= 15 % |
| PF con costes +50 % | >= 1,10 |
| Coste de equilibrio (PF=1) | >= 2x el coste realista estimado |
| Ambos lados (largos/cortos) y mitades | PF > 1 en cada uno, o explicar |
| Cota pesimista de trayectoria intra-vela | PF > 1,0 |

Fallo de cualquiera => no pasa. Pasar => solo papel, no dinero.

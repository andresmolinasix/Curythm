"""Generate test/fixtures/vectors.json from the README §12 test vectors and the lp_math.py reference.

Usage: python -I test/reference/gen_vectors.py test/reference/lp_math.py test/fixtures/vectors.json
"""
import sys, json, importlib.util
from decimal import Decimal, getcontext
getcontext().prec = 60
spec = importlib.util.spec_from_file_location("lp_math", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
out_path = sys.argv[2]
def wad(v): return str(int((Decimal(repr(v)) * Decimal(10) ** 18).to_integral_value()))
def num(v): return {"value": v, "wad": wad(v)}
def exp(ref, readme): return {"readme": readme, "reference": ref, "referenceWad": wad(ref)}

L,Pa,Pb,P = 1000.0,2500.0,3500.0,3000.0
x,y = m.amounts(L,P,Pa,Pb)
single = {"inputs": {"L": num(L), "Pa": num(Pa), "Pb": num(Pb), "P": num(P), "sigma": num(0.6), "stripLo": num(2900.0), "stripHi": num(3100.0)},
 "expected": {"x": exp(x,1.35433), "y": exp(y,4772.26), "value": exp(m.value(L,P,Pa,Pb),8835.26),
  "gamma": exp(m.gamma(L,P,Pa,Pb),-0.0030429), "cashGamma": exp(m.cash_gamma(L,P,Pa,Pb),-27386),
  "xMax": exp(m.x_max(L,Pa,Pb),3.09691), "lvrPerYear": exp(m.lvr_rate(0.6,L,P),4929),
  "stripBucket": exp(m.strip_bucket_weight_single(L,2900,3100),0.609)}}

positions = [(1000.0,2500.0,3500.0),(2000.0,2800.0,3200.0),(500.0,3200.0,4000.0)]
net = m.liquidity_net_from_positions(positions)
edges = [2500.0,2800.0,3000.0,3200.0,3500.0,4000.0]
buckets = m.strip_bucket_weights(net, edges)
book = {"inputs": {"P": num(3000.0), "positions": [{"name": n, "L": num(a), "Pa": num(b), "Pb": num(c)} for n,(a,b,c) in zip("ABC",positions)],
  "stripEdges": [num(e) for e in edges]},
 "expected": {"lActive": exp(m.l_active(net,3000.0),3000), "gammaBook": exp(m.gamma_book(net,3000.0),-0.0091),
  "deltaBook": exp(m.delta_book(net,3000.0),3.447),
  "deltaByPosition": [exp(m.delta(a,3000.0,b,c),r) for (a,b,c),r in zip(positions,[1.354,1.159,0.933])],
  "stripBuckets": [exp(v,r) for v,r in zip(buckets,[1.102,1.922,1.739,1.162,0.546])],
  "stripTotal": exp(sum(buckets),6.471)}}

V0,P0,Pa3,Pb3 = 10000.0,1677.35,1600.0,1750.0
L3 = m.liquidity_from_value(V0,P0,Pa3,Pb3); x3,y3 = m.amounts(L3,P0,Pa3,Pb3)
fees_year = V0*0.2242
market = {"inputs": {"capitalUsdc": num(V0), "P": num(P0), "Pa": num(Pa3), "Pb": num(Pb3), "poolFeeApr": num(0.2242), "sigma": num(0.568)},
 "expected": {"L": exp(L3,5511), "x": exp(x3,2.823), "y": exp(y3,5265), "gamma": exp(m.gamma(L3,P0,Pa3,Pb3),-0.0401),
  "feesPerDay": exp(fees_year/365,6.14), "lvrPerDay": exp(m.lvr_rate(0.568,L3,P0)/365,49.87),
  "sigmaFee": exp(m.sigma_fee(fees_year,L3,P0),0.199)},
 "notInV1": "Mode C (options) rows of §12.3 are omitted: options are out of v1."}

def pos(name,V,a,b,P0):
    return name,(m.liquidity_from_value(V,P0,a,b),a,b),{"name": name, "capitalUsdc": num(V), "Pa": num(a), "Pb": num(b), "joinPrice": num(P0)}
A=pos("A",10000.0,1600.0,1750.0,1677.35); B=pos("B",5000.0,1650.0,1700.0,1677.35)
C=pos("C",8000.0,1500.0,1900.0,1677.35); D=pos("D",4000.0,1680.0,1760.0,1705.0)
steps=[("t0","A, B, C join",[A,B,C],1677.35,6.673,"short 6.673"),("t1","P -> 1690",[A,B,C],1690.0,5.261,"buy back 1.412"),
 ("t2","P -> 1705 (B out of range)",[A,B,C],1705.0,3.900,"buy back 1.362"),("t3","D joins, A exits",[B,C,D],1705.0,3.772,"none (gap 0.128)"),
 ("t4","P -> 1670",[B,C,D],1670.0,6.734,"short 2.835")]
band=0.5; hedge=0.0; rows=[]
for t,ev,ps,Pt,readme,trade in steps:
    d=m.delta_book(m.liquidity_net_from_positions([p[1] for p in ps]),Pt)
    gap=d-hedge; tr=0.0
    if abs(gap)>band: tr=gap; hedge=d
    rows.append({"t":t,"event":ev,"positions":[p[0] for p in ps],"P":num(Pt),"bookDelta":exp(d,readme),"hedgeTradeEth":num(tr),"readmeTrade":trade})
rebal={"inputs":{"bandEth":num(band),"positions":[A[2],B[2],C[2],D[2]]},"steps":rows,
 "note":"Positions sized from capital at their join price (D at 1705). hedgeTradeEth = change in the short perp (positive = sell more, negative = buy back) when |book delta - hedge| > band, else 0."}

doc={"_meta":{"source":"Research README §12 (test vectors, must pass); reference values from test/reference/lp_math.py",
 "units":"P in USDC per ETH (decimal-adjusted); L in human units sqrt(ETH*USDC); ETH and USDC in whole units; rates per year unless named per day",
 "wad":"*Wad fields are the value x 1e18 as a decimal string (signed), for vm.parseJson in Solidity tests",
 "tolerance":"Solidity (C1) must match `reference` within 0.1%. `readme` is the value as printed in the README (rounded); gammaBook and sigmaFee are printed to 2-3 significant figures, so compare to `reference`, not `readme`.",
 "generator":"python -I test/reference/gen_vectors.py test/reference/lp_math.py test/fixtures/vectors.json"},
 "single":single,"book":book,"market":market,"rebalancing":rebal}
json.dump(doc,open(out_path,"w",encoding="utf-8",newline="\n"),indent=2,ensure_ascii=False)
for s in rows: print(s["t"], round(s["bookDelta"]["reference"],3), s["hedgeTradeEth"]["value"], "| readme:", s["readmeTrade"])

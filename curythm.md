# Mathematical framework.

Let's build one position from scratch, derive each Greek from it, and then lay out the full Greek family with its standard relationships. You're not wrong: there is a well-known table of relationships, and it covers more than Delta and Gamma.

---

# Part 1: Build the position

### 1a. Choose the range and the "strike"

| Input | Value | Note |
|---|---|---|
| Pool | ETH/USDC, 0.05% fee | |
| Current price P₀ | 3,000 | |
| Lower bound Pa | 2,700 | −10% |
| Upper bound Pb | 3,300 | +10% |
| **Effective strike K** | **√(Pa·Pb) ≈ 2,985** | |

One correction to the framing: **an LP position has no single strike.** Its conversion from ETH to USDC is spread across the whole range. The closest equivalent is the geometric midpoint, √(Pa·Pb), which is where the position is centered. The narrower the range, the more it behaves like one option struck at K.

### 1b. Turn capital into liquidity L

You deposit **$10,000** at P₀ = 3,000. The value formula tells you how much L that buys:

`V = L·(2√P − √Pa − P/√Pb)` → `10,000 = L × 5.3597` → **L ≈ 1,865.8**

### 1c. What you hold

| | Formula | Value |
|---|---|---|
| ETH | `L(1/√P − 1/√Pb)` | **1.585 ETH** |
| USDC | `L(√P − √Pa)` | **5,244 USDC** |
| Check | 1.585 × 3,000 + 5,244 | **10,000** ✓ |
| ETH if price ≤ 2,700 | `L(1/√Pa − 1/√Pb)` | 3.428 ETH (all ETH) |
| USDC if price ≥ 3,300 | `L(√Pb − √Pa)` | 10,232 USDC (all USDC) |

### 1d. Plug into the pool: share and fees

The pool numbers below are **assumptions** for illustration. Swap in real values from the pool.

| Input | Value |
|---|---|
| Pool active liquidity at the price | 20,000,000 *(assumed)* |
| Volume traded near the price | $200M/day *(assumed)* |
| **Your share** | 1,865.8 / 20,000,000 = **0.0093%** |
| Fees to all LPs | $200M × 0.05% = $100,000/day |
| **Your fees** | **$9.33/day ≈ $3,405/yr ≈ 34% APR** |

You earn fees only while the price stays inside 2,700–3,300.

---

# Part 2: Derive the Greeks, one derivative at a time

Each Greek is just "take the derivative of the previous one":

| # | Greek | Derivation | Formula (in range) | Value at 3,000 |
|---|---|---|---|---|
| 0 | Value | the payoff | `V = L(2√P − √Pa − P/√Pb)` | 10,000 |
| 1 | **Delta** | dV/dP | `L(1/√P − 1/√Pb)` | **1.585 ETH** |
| 2 | **Gamma** | dΔ/dP | `−L / (2P^{3/2})` | **−0.00568** per $1 |
| 2b | Cash gamma | Γ·P² | `−L√P / 2` | −51,096 |
| 3 | **Speed** | dΓ/dP | `3L / (4P^{5/2})` | +0.0000028 |

The Greeks that involve **time and volatility** don't come from V directly, because V contains no t and no σ. They come from what holding the position costs or earns over time:

| Greek | Where it comes from | Formula | Value |
|---|---|---|---|
| **Theta (income)** | Fees | `Θ_fee = fee × volume × share` | **+$3,405/yr** |
| **Theta (cost) = LVR** | Itô's lemma: `½·Γ·(dP)²`, where `(dP)² = σ²P²dt` | `σ² L √P / 4` | $4,088/yr at σ = 40%; **$9,197/yr at σ = 60%** |
| **Vega (effective)** | d(−LVR)/dσ | `−σ L √P / 2` | −30,658 per unit σ (at 60%) |
| Vanna, Charm | dΔ/dσ, dΔ/dt | `0` | No σ or t inside Δ |
| **Fee-implied vol** | σ where fees = LVR | `√(4·Θ_fee / (L√P))` | **36.5%** |

**What this says:** this position breaks even if ETH's actual volatility is **36.5%**. Below that, fees beat LVR. At 60% you lose about $5,800/yr. Narrow ranges collect more fees but need calm markets.

### Delta and Gamma across prices (the position's "ladder")

| Price | ETH (Δ) | USDC | Value | Gamma | Cash gamma |
|---|---|---|---|---|---|
| 2,600 | 3.428 | 0 | 8,913 | 0 | 0 |
| 2,700 | 3.428 | 0 | 9,255 | 0 *(switches on)* | 0 |
| 2,850 | 2.470 | 2,657 | 9,697 | −0.00613 | −49,803 |
| **3,000** | **1.585** | **5,244** | **10,000** | **−0.00568** | **−51,096** |
| 3,150 | 0.764 | 7,768 | 10,175 | −0.00528 | −52,358 |
| 3,300 | 0 | 10,232 | 10,232 | 0 *(switches off)* | 0 |
| 3,400 | 0 | 10,232 | 10,232 | 0 | 0 |

The relationship you're asking about is visible here: **Gamma is the rate at which Delta changes.** Wherever Delta is falling (inside the range), Gamma is negative. Wherever Delta is flat (outside), Gamma is zero.

---

# Part 3: The full Greek family

### 3a. Definitions

| Order | Greek | Derivative | Plain meaning |
|---|---|---|---|
| 1st | **Delta (Δ)** | ∂V/∂S | Value change per $1 move in price |
| 1st | **Vega (ν)** | ∂V/∂σ | Value change per 1 point of volatility |
| 1st | **Theta (Θ)** | ∂V/∂t | Value change per day that passes |
| 1st | **Rho (ρ)** | ∂V/∂r | Value change per 1% change in rates (in crypto: funding) |
| 2nd | **Gamma (Γ)** | ∂²V/∂S² = ∂Δ/∂S | How fast Delta changes with price |
| 2nd | **Vanna** | ∂²V/∂S∂σ = ∂Δ/∂σ | How Delta changes when volatility changes |
| 2nd | **Charm** | ∂Δ/∂t | How Delta drifts as time passes |
| 2nd | **Vomma / Volga** | ∂²V/∂σ² = ∂ν/∂σ | How Vega changes with volatility |
| 2nd | **Veta** | ∂ν/∂t | How Vega decays over time |
| 3rd | **Speed** | ∂Γ/∂S | How Gamma changes with price |
| 3rd | **Zomma** | ∂Γ/∂σ | How Gamma changes with volatility |
| 3rd | **Color** | ∂Γ/∂t | How Gamma changes over time |
| 3rd | **Ultima** | ∂³V/∂σ³ | How Vomma changes with volatility |

Day to day, desks manage mainly **Delta, Gamma, Vega and Theta**. Vanna and Vomma matter for volatility-surface risk. The third-order Greeks are for fine-tuning.

### 3b. Signs by position (the classic table, with the LP added)

| | Long call | Long put | Short call | Short put | **LP position** |
|---|---|---|---|---|---|
| Delta | + (0 to 1) | − (−1 to 0) | − | + | **+** (0 to x_max) |
| Gamma | + | + | − | − | **−** |
| Vega | + | + | − | − | **−** (effective) |
| Theta | − (pays decay) | − | + | + | **+** (fees) |
| Rho | + | − | − | + | ≈ 0 (funding on the hedge) |

**Read it this way:** anyone with **positive gamma pays theta**, and anyone with **negative gamma collects theta**. The LP is in the short-put column: it collects (fees) and is short curvature.

### 3c. The key relationships (Black-Scholes)

| # | Relationship | Meaning |
|---|---|---|
| 1 | **Γ = ∂Δ/∂S** | Gamma is how fast Delta changes. They're linked by definition. |
| 2 | **Θ = −½·σ²·S²·Γ** (with r = 0, delta-hedged) | **The Theta–Gamma trade-off: you pay theta to own gamma.** This is the same equation as fees vs LVR. |
| 3 | **Vega = σ·S²·T·Γ** | Vega and Gamma are proportional. Short Gamma means short Vega. |
| 4 | **Δ_call − Δ_put = 1** | Put-call parity: the two deltas always differ by exactly 1. |
| 5 | **Γ_call = Γ_put, Vega_call = Vega_put** | Same strike and expiry give the same curvature. |
| 6 | **Hedged P&L ≈ ½·Γ·S²·(σ²_realized − σ²_implied)·dt** | The option seller wins if realized volatility < implied. |
| 7 | Gamma and Vega peak **at-the-money**; Gamma spikes **near expiry** | Where the risk concentrates |

### 3d. Black-Scholes formulas (European options)

With `d₁ = [ln(S/K) + (r + σ²/2)T] / (σ√T)` and `d₂ = d₁ − σ√T`, where N is the normal CDF and φ is the normal density:

| Greek | Call | Put |
|---|---|---|
| Delta | N(d₁) | N(d₁) − 1 |
| Gamma | φ(d₁) / (S·σ·√T) | same |
| Vega | S·φ(d₁)·√T | same |
| Theta | −S·φ(d₁)·σ/(2√T) − rK·e^{−rT}·N(d₂) | −S·φ(d₁)·σ/(2√T) + rK·e^{−rT}·N(−d₂) |
| Rho | K·T·e^{−rT}·N(d₂) | −K·T·e^{−rT}·N(−d₂) |
| Vanna | −φ(d₁)·d₂/σ | same |
| Vomma | Vega·d₁·d₂/σ | same |
| Charm (r = 0) | φ(d₁)·d₂/(2T) | same |

### 3e. Connecting the LP to a real option

Take a **30-day put at K = 2,985, σ = 60%** (computed with the formulas above):

| | Value |
|---|---|
| Put price | $197.7 |
| Delta | −0.454 |
| **Gamma** | **+0.000768** |
| Vega | 340.8 |
| Theta | −$1,244/yr |

- **Relationship 2 checks out:** −½ × 0.6² × 3,000² × 0.000768 = −1,244 ✓.
- **To cancel the LP's gamma** (−0.00568), buy 0.00568 / 0.000768 ≈ **7.4 of these puts**, or the equivalent mix of puts and calls around 2,985. Then hedge the remaining Delta with a perp.

This is where everything connects. **The LP's fee-implied volatility (36.5%) against the options' implied volatility (60% here)** decides whether that hedge pays. In this example it doesn't: protection costs more than the fees bring in. So for this position the right move is delta-only hedging, or not LPing until fees go up or option volatility comes down.

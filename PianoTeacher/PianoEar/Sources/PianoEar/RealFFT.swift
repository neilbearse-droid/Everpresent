import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// Magnitude spectrum of a real signal.
///
/// On Apple platforms this uses vDSP. Elsewhere (Linux, where the package is
/// developed in the cloud) it falls back to a plain radix-2 FFT written in
/// Swift. Both produce the same scaling: for an input of N samples, bin k
/// holds |X[k]| where X is the ordinary unnormalised DFT. `FFTTests` checks
/// both against a direct DFT.
///
/// Not thread safe: each analysis queue owns its own instance.
public final class RealFFT {
    public let size: Int
    public var binCount: Int { size / 2 }
    let log2n: Int

    #if canImport(Accelerate)
    private let setup: FFTSetup
    private var realPart: [Float]
    private var imagPart: [Float]
    #else
    private let bitReverse: [Int]
    private let cosTable: [Float]   // twiddles for the half-size complex FFT
    private let sinTable: [Float]
    private let postCos: [Float]    // twiddles for the real-signal split
    private let postSin: [Float]
    private var re: [Float]
    private var im: [Float]
    #endif

    /// - Parameter size: FFT length, a power of two of at least 16.
    public init(size: Int) {
        precondition(size >= 16 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        self.log2n = size.trailingZeroBitCount
        let half = size / 2
        #if canImport(Accelerate)
        setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2))!
        realPart = [Float](repeating: 0, count: half)
        imagPart = [Float](repeating: 0, count: half)
        #else
        let bits = half.trailingZeroBitCount
        var rev = [Int](repeating: 0, count: half)
        for i in 0..<half {
            var r = 0, v = i
            for _ in 0..<bits { r = (r << 1) | (v & 1); v >>= 1 }
            rev[i] = r
        }
        bitReverse = rev
        cosTable = (0..<half / 2 + 1).map { Float(cos(-2 * Double.pi * Double($0) / Double(half))) }
        sinTable = (0..<half / 2 + 1).map { Float(sin(-2 * Double.pi * Double($0) / Double(half))) }
        postCos = (0...half).map { Float(cos(-2 * Double.pi * Double($0) / Double(size))) }
        postSin = (0...half).map { Float(sin(-2 * Double.pi * Double($0) / Double(size))) }
        re = [Float](repeating: 0, count: half)
        im = [Float](repeating: 0, count: half)
        #endif
    }

    #if canImport(Accelerate)
    deinit { vDSP_destroy_fftsetup(setup) }
    #endif

    /// Writes |X[k]| for k in 0..<size/2 into `output`.
    /// - Parameter input: exactly `size` samples (already windowed and padded).
    public func magnitudes(of input: UnsafeBufferPointer<Float>, into output: UnsafeMutableBufferPointer<Float>) {
        precondition(input.count == size && output.count >= binCount)
        let half = binCount
        #if canImport(Accelerate)
        realPart.withUnsafeMutableBufferPointer { rp in
            imagPart.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { packed in
                    vDSP_ctoz(packed, 2, &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                // vDSP packs the (purely real) Nyquist bin into imagp[0] and
                // scales everything by 2.
                let dc = abs(rp[0])
                vDSP_zvabs(&split, 1, output.baseAddress!, 1, vDSP_Length(half))
                output[0] = dc
                var scale: Float = 0.5
                vDSP_vsmul(output.baseAddress!, 1, &scale, output.baseAddress!, 1, vDSP_Length(half))
            }
        }
        #else
        // Pack even samples as real, odd samples as imaginary, in bit-reversed order.
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                for i in 0..<half {
                    let j = bitReverse[i]
                    re[j] = input[2 * i]
                    im[j] = input[2 * i + 1]
                }
                // Iterative radix-2 complex FFT of length `half`.
                var len = 2
                while len <= half {
                    let step = half / len
                    let halfLen = len / 2
                    var start = 0
                    while start < half {
                        var t = 0
                        for k in 0..<halfLen {
                            let wr = cosTable[t], wi = sinTable[t]
                            let a = start + k, b = a + halfLen
                            let xr = re[b] * wr - im[b] * wi
                            let xi = re[b] * wi + im[b] * wr
                            re[b] = re[a] - xr; im[b] = im[a] - xi
                            re[a] += xr; im[a] += xi
                            t += step
                        }
                        start += len
                    }
                    len <<= 1
                }
                // Split the half-size complex result into the real signal's spectrum.
                for k in 0..<half {
                    let nk = k == 0 ? 0 : half - k
                    let zr = re[k], zi = im[k]
                    let cr = re[nk], ci = -im[nk]          // conj(Z[N/2 - k])
                    let er = 0.5 * (zr + cr), ei = 0.5 * (zi + ci)
                    let dr = 0.5 * (zr - cr), di = 0.5 * (zi - ci)
                    // odd part = d / i = (di, -dr)
                    let orr = di, oi = -dr
                    let wr = postCos[k], wi = postSin[k]
                    let xr = er + orr * wr - oi * wi
                    let xi = ei + orr * wi + oi * wr
                    output[k] = (xr * xr + xi * xi).squareRoot()
                }
            }
        }
        #endif
    }
}

#requires -Version 5.1
# CudaVerify.ps1 - Zero-Python CUDA Driver API (nvcuda.dll) multi-SM enumeration and live compute check.

function Initialize-GpuUlCudaInterop {
    if ('GpuUl.CudaVerifier' -as [type]) {
        return
    }

    $csharp = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace GpuUl
{
    public class CudaVerifyResult
    {
        public string DeviceName { get; set; }
        public int ComputeMajor { get; set; }
        public int ComputeMinor { get; set; }
        public int SmCount { get; set; }
        public int CudaCores { get; set; }
        public int PtxNSmid { get; set; }
        public int DistinctSmids { get; set; }
        public int MinSmid { get; set; }
        public int MaxSmid { get; set; }
        public int BlockCount { get; set; }
        public int ThreadsPerBlock { get; set; }
        public long TotalThreads { get; set; }
        public uint ErrorCount { get; set; }
        public double ElapsedMs { get; set; }
        public bool Passed { get; set; }
    }

    public static class CudaVerifier
    {
        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuInit(uint flags);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuDeviceGet(out int device, int ordinal);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuDeviceGetName(StringBuilder name, int len, int device);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuDeviceGetAttribute(out int pi, int attrib, int device);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuCtxCreate_v2(out IntPtr pctx, uint flags, int dev);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuCtxDestroy_v2(IntPtr ctx);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuCtxSynchronize();

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuModuleLoadData(out IntPtr module, byte[] image);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuModuleUnload(IntPtr module);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuModuleGetFunction(out IntPtr hfunc, IntPtr hmod, string name);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuMemAlloc_v2(out ulong dptr, UIntPtr bytesize);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuMemFree_v2(ulong dptr);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuMemsetD32_v2(ulong dstDevice, uint ui, UIntPtr count);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuMemcpyDtoH_v2(IntPtr dstHost, ulong srcDevice, UIntPtr byteCount);

        [DllImport("nvcuda.dll", CallingConvention = CallingConvention.StdCall)]
        private static extern int cuLaunchKernel(
            IntPtr f,
            uint gridDimX, uint gridDimY, uint gridDimZ,
            uint blockDimX, uint blockDimY, uint blockDimZ,
            uint sharedMemBytes,
            IntPtr hStream,
            IntPtr[] kernelParams,
            IntPtr[] extra);

        private static void Check(int rc, string name)
        {
            if (rc != 0)
            {
                throw new InvalidOperationException(string.Format("{0} failed with CUresult={1}", name, rc));
            }
        }

        private static int CoresPerSm(int major, int minor)
        {
            if (major == 5) return 128;
            if (major == 6 && minor == 0) return 64;
            if (major == 6) return 128;
            if (major == 7) return 64;
            if (major == 8 && minor == 0) return 64;
            if (major == 8 && minor >= 6) return 128;
            if (major >= 9) return 128;
            return 128;
        }

        private static string BuildPtx(int major, int minor, int iterations)
        {
            string ptxVer;
            if (major >= 12) ptxVer = "8.7";
            else if (major >= 10) ptxVer = "8.6";
            else if (major == 9) ptxVer = "8.0";
            else if (major == 8 && minor >= 9) ptxVer = "7.8";
            else if (major == 8) ptxVer = "7.5";
            else if (major == 7) ptxVer = "7.0";
            else ptxVer = "6.5";
            string target = string.Format("sm_{0}{1}", major, minor);
            int expectedInt = iterations * 3;
            float expectedFloat = iterations * 2.0f;
            uint expectedFloatBits = BitConverter.ToUInt32(BitConverter.GetBytes(expectedFloat), 0);

            return string.Format(
@".version {0}
.target {1}
.address_size 64

.visible .entry sm_verify(
    .param .u64 out_smid,
    .param .u64 out_nsmid,
    .param .u64 out_err
) {{
    .reg .u32 %r<12>;
    .reg .f32 %f<4>;
    .reg .u64 %rd<8>;
    .reg .pred %p<5>;

    mov.u32 %r0, %ctaid.x;
    mov.u32 %r2, %tid.x;
    mov.u32 %r4, %smid;
    mov.u32 %r5, %nsmid;

    mov.u32 %r6, 0;
    mov.u32 %r7, 0;
    mov.f32 %f0, 0f00000000;
    mov.f32 %f1, 0f3f800000;
    mov.f32 %f2, 0f40000000;
L_LOOP:
    add.u32 %r7, %r7, 3;
    fma.rn.f32 %f0, %f1, %f2, %f0;
    add.u32 %r6, %r6, 1;
    setp.lt.u32 %p0, %r6, {2};
    @%p0 bra L_LOOP;

    setp.ne.u32 %p1, %r7, {3};
    setp.ne.f32 %p2, %f0, 0f{4:x8};
    or.pred %p3, %p1, %p2;
    selp.u32 %r8, 1, 0, %p3;

    setp.ne.u32 %p0, %r2, 0;
    @%p0 bra L_ERR;
    ld.param.u64 %rd0, [out_smid];
    ld.param.u64 %rd1, [out_nsmid];
    cvt.u64.u32 %rd2, %r0;
    shl.b64 %rd2, %rd2, 2;
    add.u64 %rd3, %rd0, %rd2;
    st.global.u32 [%rd3], %r4;
    st.global.u32 [%rd1], %r5;
L_ERR:
    setp.eq.u32 %p0, %r8, 0;
    @%p0 bra L_DONE;
    ld.param.u64 %rd4, [out_err];
    atom.global.add.u32 %r9, [%rd4], 1;
L_DONE:
    ret;
}}
", ptxVer, target, iterations, expectedInt, expectedFloatBits);
        }

        public static CudaVerifyResult RunVerify(int deviceOrdinal, int blocksPerSm, int threadsPerBlock, int iterations, int expectedSmCount)
        {
            Check(cuInit(0), "cuInit");
            int dev;
            Check(cuDeviceGet(out dev, deviceOrdinal), "cuDeviceGet");

            StringBuilder nameSb = new StringBuilder(256);
            Check(cuDeviceGetName(nameSb, nameSb.Capacity, dev), "cuDeviceGetName");

            int smCount, ccMaj, ccMin;
            Check(cuDeviceGetAttribute(out smCount, 16, dev), "cuDeviceGetAttribute(MULTIPROCESSOR_COUNT)");
            Check(cuDeviceGetAttribute(out ccMaj, 75, dev), "cuDeviceGetAttribute(COMPUTE_CAPABILITY_MAJOR)");
            Check(cuDeviceGetAttribute(out ccMin, 76, dev), "cuDeviceGetAttribute(COMPUTE_CAPABILITY_MINOR)");

            IntPtr ctx = IntPtr.Zero;
            IntPtr mod = IntPtr.Zero;
            ulong dSmid = 0, dNSmid = 0, dErr = 0;

            try
            {
                Check(cuCtxCreate_v2(out ctx, 0, dev), "cuCtxCreate_v2");

                string ptxStr = BuildPtx(ccMaj, ccMin, iterations);
                byte[] ptxBytes = Encoding.ASCII.GetBytes(ptxStr + "\0");
                Check(cuModuleLoadData(out mod, ptxBytes), "cuModuleLoadData");

                IntPtr fn;
                Check(cuModuleGetFunction(out fn, mod, "sm_verify"), "cuModuleGetFunction");

                int nBlocks = smCount * blocksPerSm;
                Check(cuMemAlloc_v2(out dSmid, (UIntPtr)(nBlocks * 4)), "cuMemAlloc(smid)");
                Check(cuMemAlloc_v2(out dNSmid, (UIntPtr)4), "cuMemAlloc(nsmid)");
                Check(cuMemAlloc_v2(out dErr, (UIntPtr)4), "cuMemAlloc(err)");
                Check(cuMemsetD32_v2(dErr, 0, (UIntPtr)1), "cuMemsetD32(err)");

                GCHandle hP0 = GCHandle.Alloc(dSmid, GCHandleType.Pinned);
                GCHandle hP1 = GCHandle.Alloc(dNSmid, GCHandleType.Pinned);
                GCHandle hP2 = GCHandle.Alloc(dErr, GCHandleType.Pinned);
                Stopwatch sw = Stopwatch.StartNew();
                try
                {
                    IntPtr[] kparams = new IntPtr[] {
                        hP0.AddrOfPinnedObject(),
                        hP1.AddrOfPinnedObject(),
                        hP2.AddrOfPinnedObject()
                    };
                    Check(cuLaunchKernel(fn, (uint)nBlocks, 1, 1, (uint)threadsPerBlock, 1, 1, 0, IntPtr.Zero, kparams, null), "cuLaunchKernel");
                    Check(cuCtxSynchronize(), "cuCtxSynchronize");
                }
                finally
                {
                    sw.Stop();
                    hP0.Free();
                    hP1.Free();
                    hP2.Free();
                }

                uint[] smids = new uint[nBlocks];
                uint[] nsmidArr = new uint[1];
                uint[] errArr = new uint[1];

                GCHandle gSmid = GCHandle.Alloc(smids, GCHandleType.Pinned);
                GCHandle gNSmid = GCHandle.Alloc(nsmidArr, GCHandleType.Pinned);
                GCHandle gErr = GCHandle.Alloc(errArr, GCHandleType.Pinned);
                try
                {
                    Check(cuMemcpyDtoH_v2(gSmid.AddrOfPinnedObject(), dSmid, (UIntPtr)(nBlocks * 4)), "cuMemcpyDtoH(smid)");
                    Check(cuMemcpyDtoH_v2(gNSmid.AddrOfPinnedObject(), dNSmid, (UIntPtr)4), "cuMemcpyDtoH(nsmid)");
                    Check(cuMemcpyDtoH_v2(gErr.AddrOfPinnedObject(), dErr, (UIntPtr)4), "cuMemcpyDtoH(err)");
                }
                finally
                {
                    gSmid.Free();
                    gNSmid.Free();
                    gErr.Free();
                }

                HashSet<uint> uniq = new HashSet<uint>();
                uint minS = uint.MaxValue;
                uint maxS = 0;
                for (int i = 0; i < smids.Length; i++)
                {
                    uniq.Add(smids[i]);
                    if (smids[i] < minS) minS = smids[i];
                    if (smids[i] > maxS) maxS = smids[i];
                }

                bool smMatch = (expectedSmCount <= 0) || (smCount == expectedSmCount);
                bool ok = smMatch && ((int)nsmidArr[0] == smCount) && (uniq.Count == smCount) && (errArr[0] == 0);

                return new CudaVerifyResult
                {
                    DeviceName = nameSb.ToString(),
                    ComputeMajor = ccMaj,
                    ComputeMinor = ccMin,
                    SmCount = smCount,
                    CudaCores = smCount * CoresPerSm(ccMaj, ccMin),
                    PtxNSmid = (int)nsmidArr[0],
                    DistinctSmids = uniq.Count,
                    MinSmid = (int)minS,
                    MaxSmid = (int)maxS,
                    BlockCount = nBlocks,
                    ThreadsPerBlock = threadsPerBlock,
                    TotalThreads = (long)nBlocks * (long)threadsPerBlock,
                    ErrorCount = errArr[0],
                    ElapsedMs = Math.Round(sw.Elapsed.TotalMilliseconds, 2),
                    Passed = ok
                };
            }
            finally
            {
                if (dSmid != 0) cuMemFree_v2(dSmid);
                if (dNSmid != 0) cuMemFree_v2(dNSmid);
                if (dErr != 0) cuMemFree_v2(dErr);
                if (mod != IntPtr.Zero) cuModuleUnload(mod);
                if (ctx != IntPtr.Zero) cuCtxDestroy_v2(ctx);
            }
        }
    }
}
'@

    Add-Type -TypeDefinition $csharp -Language CSharp
}

function Invoke-CudaSmVerify {
    param(
        [int]$DeviceOrdinal = 0,
        [int]$BlocksPerSm = 64,
        [int]$ThreadsPerBlock = 256,
        [int]$Iterations = 1024,
        [int]$ExpectedSmCount = 0
    )

    Initialize-GpuUlCudaInterop
    return [GpuUl.CudaVerifier]::RunVerify($DeviceOrdinal, $BlocksPerSm, $ThreadsPerBlock, $Iterations, $ExpectedSmCount)
}

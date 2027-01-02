# PrecompileTools workload — exercises call paths that don't require __init__ to
# have run (i.e. no CACHE_DIR, no network).
@compile_workload begin
    _ = terms_notice()

    # ── Catalog parsing from bundled files ───────────────────────────────────────
    # Not through `find_datasets`, which needs CACHE_DIR.
    for s in _SOURCES
        _read_catalog(_bundled_catalog_path(s.name), s.name)
    end

    # CMRxRecon2024 .mat→ISMRMRD conversion + load (synthetic; no network/CACHE_DIR).
    let
        _pc_k = ComplexF32.(reshape(1:(6 * 4 * 2 * 1 * 2), 6, 4, 2, 1, 2))
        _pc_mask = falses(6, 4, 2)
        _pc_mask[:, [1, 3], 1] .= true
        _pc_mask[:, [2, 4], 2] .= true
        _pc_h5 = tempname() * ".h5"
        try
            _cmrxrecon_to_ismrmrd(_pc_k, _pc_mask, _pc_h5)
            load_ismrmrd(_pc_h5)
        finally
            isfile(_pc_h5) && rm(_pc_h5; force = true)
            isfile(_pc_h5 * ".part") && rm(_pc_h5 * ".part"; force = true)
        end
    end

    # ── Extraction from a gzip stream (synthetic; no network) ─────────────────────
    # A gzip stream starts with a 10-byte header, followed by the first DEFLATE block.
    let
        _pc_gz = transcode(CodecZlib.GzipCompressor, rand(UInt8, 60_000))
        _pc_read = (first_byte, last_byte) -> _pc_gz[(first_byte + 1):min(last_byte + 1, end)]
        _inflate_member(Zran.Checkpoint(10, 0, 0, 0x00, UInt8[]), 0, 16, _pc_read)
        Zran.read_index(IOBuffer([Zran._INDEX_MAGIC; zeros(UInt8, 16)]))
        TarIO.header_matches(zeros(UInt8, TarIO.BLOCK), 0)
    end
end

# Work on many datasets at a time.

const _PARALLEL_FILES = 3
# After this many failures without a success between them, the cause is probably common to all
# datasets, such as an expired link.
const _MAX_FAILURES_IN_A_ROW = 5

"""
    BatchError

Thrown by a call for many datasets after the others were finished, if some failed.

- `failed::Vector{Pair{DatasetEntry, Exception}}`: the datasets that failed, and why.
- `not_tried::Vector{DatasetEntry}`: the datasets left when the call gave up, after
  $(_MAX_FAILURES_IN_A_ROW) failures in a row.
- `total::Int`: the number of datasets in the call.

Repeating the call works on these datasets only, because the files of the others are there.
"""
struct BatchError <: Exception
    failed::Vector{Pair{DatasetEntry, Exception}}
    not_tried::Vector{DatasetEntry}
    total::Int
end

function Base.showerror(io::IO, err::BatchError)
    print(io, "BatchError: ", length(err.failed), " of ", err.total, " datasets failed")
    isempty(err.not_tried) || print(io, ", and ", length(err.not_tried), " were not tried")
    print(io, ". Repeat the call to work on these only.")
    for (e, cause) in first(err.failed, 5)
        print(io, "\n  ", e.source, ":", e.id, ": ", first(eachline(IOBuffer(sprint(showerror, cause)))))
    end
    length(err.failed) > 5 && print(io, "\n  … (see the field `failed`)")
    return nothing
end

# Download the missing files of `entries` and return `finish(entry, path)` of each. `plans` holds the
# results of `_missing_files`.
function _batch(
        finish, entries::AbstractVector{DatasetEntry}, plans::AbstractVector;
        dir::Union{AbstractString, Nothing}, progress::Bool = true,
        max_bytes::Union{Integer, Nothing} = nothing, ntasks::Integer = _PARALLEL_FILES,
    )
    ntasks > 0 || throw(ArgumentError("ntasks must be positive, got $(ntasks)"))
    Base.require_one_based_indexing(entries)
    nbytes = [_nbytes(e, files) for (e, (_, files)) in zip(entries, plans)]
    incomplete = [i for (i, (_, files)) in pairs(plans) if !isempty(files)]
    isempty(incomplete) || _check_download(
        entries[incomplete], sum(nbytes), first(plans[first(incomplete)]); dir, max_bytes,
    )

    # Members of an archive in the order of the archive share the link to it.
    queue = sortperm(entries; by = e -> (e.location.address, e.location.offset))
    readers = Dict{Tuple{Access, String}, ArchiveReader}()
    results = Vector{String}(undef, length(entries))
    failures = Vector{Union{Exception, Nothing}}(nothing, length(entries))
    tried = falses(length(entries))
    state = ReentrantLock()
    stop = Ref(false)
    failures_in_a_row = Ref(0)

    _with_progress(sum(nbytes; init = 0), "Downloading $(length(incomplete)) datasets "; progress) do show_total
        done = zeros(Int, length(entries))
        total_done = Ref(0)
        function work_on(i)
            path, files = plans[i]
            before = 0
            for (dest, loc) in files
                reader = lock(() -> get!(() -> ArchiveReader(loc), readers, (loc.access, loc.address)), state)
                update = function (n)
                    stop[] && throw(InterruptException())
                    return lock(state) do
                        total_done[] += before + n - done[i]
                        done[i] = before + n
                        show_total(total_done[])
                    end
                end
                _fetch_file(loc, dest; reader, update, expected = something(loc.size, entries[i].size_bytes, Some(nothing)))
                before += filesize(dest)
            end
            return finish(entries[i], path)
        end
        function worker()
            while true
                i = lock(() -> stop[] || isempty(queue) ? nothing : popfirst!(queue), state)
                i === nothing && return
                tried[i] = true
                try
                    results[i] = work_on(i)
                    lock(() -> failures_in_a_row[] = 0, state)
                catch err
                    lock(state) do
                        failures[i] = err
                        failures_in_a_row[] += 1
                        failures_in_a_row[] >= _MAX_FAILURES_IN_A_ROW && empty!(queue)
                    end
                end
            end
            return
        end
        try
            _wait_interruptibly([Threads.@spawn(worker()) for _ in 1:min(ntasks, length(entries))])
        catch
            stop[] = true
            rethrow()
        end
    end
    failed = Pair{DatasetEntry, Exception}[entries[i] => err for (i, err) in pairs(failures) if err !== nothing]
    isempty(failed) || throw(BatchError(failed, entries[.!tried], length(entries)))
    return results
end

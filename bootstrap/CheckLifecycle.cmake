cmake_minimum_required(VERSION 3.20)
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap lifecycle")
file(MAKE_DIRECTORY "${work}")
set(path "${work}/main.e")
set(grammar "${CMAKE_CURRENT_LIST_DIR}/../src/Parser/Elite.sdf3")

function(compare source)
    file(WRITE "${path}" "${source}\n")
    foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
        execute_process(COMMAND "${compiler}" --run "${path}"
                        RESULT_VARIABLE result OUTPUT_VARIABLE output TIMEOUT 15)
        if(NOT result STREQUAL "42")
            message(FATAL_ERROR "${compiler} returned ${result}, expected 42 for ${source}\n${output}")
        endif()
    endforeach()
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
                    OUTPUT_FILE "${work}/module.ll" COMMAND_ERROR_IS_FATAL ANY)
    if(OPT)
        execute_process(COMMAND "${OPT}" -passes=verify -disable-output "${work}/module.ll"
                        COMMAND_ERROR_IS_FATAL ANY)
    endif()
endfunction()

compare([=[
func putchar(code: Int) -> Int;
lifecycle @drop = onScopeExit(exclusive, 0);
struct Tag { let code: Int; }
@drop func closeTag(tag: Tag) -> Void { putchar(tag.code); }
func main() -> Int {
    let a = Tag(65);
    return 42;
}
]=])
compare([=[
func putchar(code: Int) -> Int;
lifecycle @share = onBindingCopied(exclusive, 0);
lifecycle @drop = onScopeExit(exclusive, 0);
struct Tag { let code: Int; }
@share func shareTag(tag: Tag) -> Void { putchar(83); }
@drop func closeTag(tag: Tag) -> Void { putchar(tag.code); }
func main() -> Int {
    let a = Tag(65);
    let b = a;
    return 42;
}
]=])
compare([=[
lifecycle @share = onBindingCopied(exclusive, 0);
lifecycle @drop = onScopeExit(exclusive, 0);
struct Tag { let code: Int; let hits: *Int; }
@share func shareTag(tag: Tag) -> Void { *tag.hits = *tag.hits + 1; }
@drop func closeTag(tag: Tag) -> Void { *tag.hits = *tag.hits + 10; }
struct Box { let tag: Tag; }
func read(tag: Tag) -> Int { return tag.code; }
func echo(tag: Tag) -> Tag { return tag; }
func make(hits: *Int) -> Tag { return Tag(7, hits); }
func named(tag: Tag) -> Int { return tag.code; }
func main() -> Int {
    let hits = new Int(0);
    let a = Tag(7, hits);
    if (read(a) != 7 || named(tag: a) != 7 || *hits != 0) { return 1; }
    let echoed = echo(a);
    if (echoed.code != 7 || *hits != 1) { return 2; }
    let box = Box(a);
    if (box.tag.code != 7 || *hits != 2) { return 3; }
    if (read(make(hits)) != 7 || *hits != 12) { return 4; }
    return 42;
}
]=])

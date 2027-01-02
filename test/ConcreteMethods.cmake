execute_process(COMMAND "${ELITE}" --emit-ir "${SOURCE}"
    OUTPUT_VARIABLE ir RESULT_VARIABLE ir_status COMMAND_ERROR_IS_FATAL ANY)
if(NOT ir_status EQUAL 0)
    message(FATAL_ERROR "emit-ir failed")
endif()

# Exact class values keep the shared owner and instance pointer, not method slots.
if(NOT ir MATCHES "StructDecl [^\n]*@OffsetCounter[^\n]*@\\$owner[^\n]*@\\$instance")
    message(FATAL_ERROR "exact class view lost the instance pointer:\n${ir}")
endif()
if(ir MATCHES "StructDecl [^\n]*@OffsetCounter[^\n]*@\\$method\\$")
    message(FATAL_ERROR "exact class still stores per-method Fn slots:\n${ir}")
endif()

# item.value() on OffsetCounter must be a direct implementation call.
if(NOT ir MATCHES "DirectCallExpr : Int32 [^\n]*@\\$call\\$OffsetCounter\\$value")
    message(FATAL_ERROR "concrete OffsetCounter.value() was not a direct call:\n${ir}")
endif()
if(NOT ir MATCHES "DirectCallExpr : Int32 [^\n]*@\\$impl\\$OffsetCounter\\$[^\n]*\\$value")
    message(FATAL_ERROR "exact dispatch entry did not reach the leaf implementation:\n${ir}")
endif()

# Interface and base-class views still load a method slot.
if(NOT ir MATCHES "FieldRefExpr [^\n]*@\\$method\\$value")
    message(FATAL_ERROR "interface dispatch lost the method slot:\n${ir}")
endif()
if(NOT ir MATCHES "IndirectCallExpr")
    message(FATAL_ERROR "interface or base-class call lost indirect dispatch:\n${ir}")
endif()

# A concrete call site must not load OffsetCounter's method table.
if(ir MATCHES "FieldRefExpr [^\n]*OffsetCounter[^\n]*@\\$method\\$")
    message(FATAL_ERROR "concrete class call still loaded a $method$ slot:\n${ir}")
endif()

execute_process(COMMAND "${ELITE}" --run "${SOURCE}" RESULT_VARIABLE run_status)
if(NOT run_status EQUAL 42)
    message(FATAL_ERROR "concrete method program returned ${run_status}")
endif()

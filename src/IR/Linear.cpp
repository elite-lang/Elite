#include "Linear.h"
#include "AST/EliteNodes.h"
#include <stdexcept>
#include "AST/Print.h"

namespace Elite::IR {
namespace {
struct Builder {
    Program code;
    size_t next = 0;

    size_t emit(Op op, std::vector<size_t> operands, std::string literal = {})
    {
        auto id = next++;
        code.push_back({op, id, std::move(literal), std::move(operands)});
        return id;
    }

    size_t expression(const AST::Expr& expr)
    {
        if (expr.is<AST::WideIntLiteral>())
            return emit(Op::Integer, {}, expr.as<AST::WideIntLiteral>().spelling());
        if (expr.is<AST::IntLiteral>())
            return emit(Op::Integer, {}, std::to_string(expr.as<AST::IntLiteral>().value()));
        if (expr.is<AST::FloatLiteral>())
            return emit(Op::Literal, {}, expr.as<AST::FloatLiteral>().spelling());
        if (expr.is<AST::BoolLiteral>())
            return emit(Op::Literal, {}, expr.as<AST::BoolLiteral>().value() ? "true" : "false");
        if (expr.is<AST::NullLiteral>())
            return emit(Op::Literal, {}, "null");
        if (expr.is<AST::StringLiteral>()) {
            std::string out;
            AST::appendQuoted(out, expr.as<AST::StringLiteral>().value());
            return emit(Op::Literal, {}, std::move(out));
        }
        if (expr.is<AST::UnaryExpr>()) {
            auto unary = expr.as<AST::UnaryExpr>();
            return emit(Op::Unary, {expression(unary.operand())}, unary.op());
        }
        if (expr.is<AST::PostfixExpr>()) {
            auto post = expr.as<AST::PostfixExpr>();
            return emit(Op::Postfix, {expression(post.operand())}, post.op());
        }
        if (expr.is<AST::AssignExpr>()) {
            auto a = expr.as<AST::AssignExpr>();
            return emit(Op::Assign, {expression(a.target()), expression(a.value())}, a.op());
        }
        if (expr.is<AST::MemberExpr>()) {
            auto m = expr.as<AST::MemberExpr>();
            return emit(Op::Member, {expression(m.object())}, m.member().name());
        }
        if (expr.is<AST::NamedArg>()) {
            auto arg = expr.as<AST::NamedArg>();
            return emit(Op::NamedArg, {expression(arg.value())}, arg.name());
        }
        if (expr.is<AST::NewRows>()) {
            auto a = expr.as<AST::NewRows>();
            return emit(Op::Allocate, {expression(a.rows()), expression(a.columns())},
                        "rows " + a.type().as<AST::NamedType>().name());
        }
        if (expr.is<AST::NewExpr>()) {
            auto a = expr.as<AST::NewExpr>();
            bool array = !a.dimensions().empty();
            std::vector<size_t> args;
            for (auto arg : array ? a.dimensions() : a.arguments()) args.push_back(expression(arg));
            return emit(Op::Allocate, std::move(args), (array ? "array " : "") + a.type().as<AST::NamedType>().name());
        }
        if (expr.is<AST::SliceExpr>()) {
            auto slice = expr.as<AST::SliceExpr>();
            std::vector<size_t> args{expression(slice.object())};
            if (slice.lower()) args.push_back(expression(slice.lower().value()));
            if (slice.upper()) args.push_back(expression(slice.upper().value()));
            std::string range = slice.lower() ? "start:" : ":";
            if (slice.upper()) range += "end";
            return emit(Op::Slice, std::move(args), range);
        }
        if (expr.is<AST::IndexExpr>()) {
            auto index = expr.as<AST::IndexExpr>();
            std::vector<size_t> args{expression(index.object())};
            for (auto& i : index.indices())
                args.push_back(expression(i));
            return emit(Op::Index, std::move(args));
        }
        if (expr.is<AST::ListNode>()) {
            std::vector<size_t> items;
            for (auto& item : expr.as<AST::ListNode>().items())
                items.push_back(expression(item.as<AST::Expr>()));
            return emit(Op::List, std::move(items));
        }
        if (expr.is<AST::Identifier>())
            return emit(Op::Name, {}, expr.as<AST::Identifier>().name());
        if (expr.is<AST::BinaryExpr>()) {
            auto binary = expr.as<AST::BinaryExpr>();
            Op op;
            if (binary.op() == "+") op = Op::Add;
            else if (binary.op() == "*") op = Op::Multiply;
            else if (binary.op() == "**") op = Op::Power;
            else if (binary.op() == "&&" || binary.op() == "||")
                throw std::invalid_argument("short circuit requires control flow");
            else op = Op::Binary;
            auto lhs = expression(binary.left());
            auto rhs = expression(binary.right());
            return emit(op, {lhs, rhs}, op == Op::Binary ? binary.op() : "");
        }
        if (expr.is<AST::CallExpr>()) {
            auto call = expr.as<AST::CallExpr>();
            std::vector<size_t> args{expression(call.callee())};
            for (auto& argument : call.arguments())
                args.push_back(expression(argument));
            return emit(Op::Call, std::move(args));
        }
        throw std::invalid_argument("unsupported IR expression " + expr.kind());
    }

    void statement(const AST::Stmt& stmt)
    {
        if (stmt.is<AST::Block>()) {
            code.push_back({Op::BeginBlock, {}, {}, {}});
            for (auto& child : stmt.as<AST::Block>().statements())
                statement(child);
            code.push_back({Op::EndBlock, {}, {}, {}});
        } else if (stmt.is<AST::DeleteStmt>() || stmt.is<AST::DeleteArrayStmt>()) {
            bool array = stmt.is<AST::DeleteArrayStmt>();
            auto target = array ? stmt.as<AST::DeleteArrayStmt>().target() : stmt.as<AST::DeleteStmt>().target();
            auto value = expression(target);
            code.push_back({Op::Free, {}, array ? "[]" : "", {value}});
        } else if (stmt.is<AST::ExprStmt>()) {
            expression(stmt.as<AST::ExprStmt>().expression());
        } else if (stmt.is<AST::ReturnStmt>()) {
            auto value = stmt.as<AST::ReturnStmt>().value();
            std::vector<size_t> args;
            if (value)
                args.push_back(expression(value.value()));
            code.push_back({Op::Return, {}, {}, std::move(args)});
        } else
            throw std::invalid_argument("unsupported IR statement " + stmt.kind());
    }
};
}

Program lower(AST::NodeRef root)
{
    Builder builder;
    for (auto& statement : AST::Program(root).statements())
        builder.statement(statement);
    return std::move(builder.code);
}

std::string print(const Program& program)
{
    std::string text;
    for (const auto& inst : program) {
        if (inst.result)
            text += "%" + std::to_string(*inst.result) + " = ";
        switch (inst.op) {
        case Op::Unary: text += "unary " + inst.literal; break;
        case Op::Postfix: text += "postfix " + inst.literal; break;
        case Op::Binary: text += "binary " + inst.literal; break;
        case Op::Assign: text += "assign " + inst.literal; break;
        case Op::Member: text += "member " + inst.literal; break;
        case Op::NamedArg: text += "arg " + inst.literal; break;
        case Op::Allocate: text += "new " + inst.literal; break;
        case Op::Free: text += "delete" + inst.literal; break;
        case Op::Slice: text += "slice " + inst.literal; break;
        case Op::Index: text += "index"; break;
        case Op::List: text += "list"; break;
        case Op::Literal:
        case Op::Integer: text += "const " + inst.literal; break;
        case Op::Name: text += "name " + inst.literal; break;
        case Op::Add: text += "add"; break;
        case Op::Multiply: text += "mul"; break;
        case Op::Power: text += "pow"; break;
        case Op::Call: text += "call"; break;
        case Op::BeginBlock: text += "block"; break;
        case Op::EndBlock: text += "end"; break;
        case Op::Return: text += "ret"; break;
        }
        for (size_t i = 0; i < inst.operands.size(); ++i)
            text += (i ? ", %" : " %") + std::to_string(inst.operands[i]);
        text += '\n';
    }
    return text;
}
}

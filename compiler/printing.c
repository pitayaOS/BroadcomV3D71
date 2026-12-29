// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* printing.c: text that a function writes to a log (metal::os_log). The program does not make the text. It puts a line into the job's log for each call:
 * the address of what the compiler knows of the call (its description, in the program's own memory), and the numbers that go into the text, as
 * Metal's compiler lays them out for whoever writes it. After the job the plug-in puts both together (BroadcomV3D71Printing.m).
 *
 * The log starts with four words (struct v3dc_log): how many bytes are used, how many there are, the least level that is wanted, and how many lines were
 * left out. Its address is the word V3DC_LOG_WORD; 0: nobody wants the text, and the program goes past the call. A line's place is the counter
 * before it was raised by the line's bytes, so that threads do not meet. Where the log is full a line is counted and left out. The counter stays below
 * the end by a line's bytes for each thread that runs at once, however many threads come: nobody raises it that finds it behind the end. */
#include "air_inside.h"

/* The words of a value of 64 bits that is only printed (a float is printed as one of these, which the GPU does not have): NULL if it is none that
 * is written. What is too small for a float of 32 bits with all its digits is 0, as in the function itself. */
static nir_def *
long_float(struct translator *t, LLVMValueRef v, unsigned depth)
{
	nir_builder *b = &t->b;
	if (LLVMIsUndef(v) || LLVMIsPoison(v))
		return nir_imm_ivec2(b, 0, 0);
	if (LLVMIsAConstantFP(v) != NULL) {
		LLVMBool lost;
		const double number = LLVMConstRealGetDouble(v, &lost);
		uint32_t words[2];
		memcpy(words, &number, 8);
		return nir_imm_ivec2(b, (int)words[0], (int)words[1]);
	}
	if (LLVMIsAInstruction(v) == NULL || depth > 8)
		return NULL;
	if (LLVMGetInstructionOpcode(v) == LLVMSelect) {
		struct value *which = get(t, LLVMGetOperand(v, 0));
		nir_def *yes = long_float(t, LLVMGetOperand(v, 1), depth + 1), *no = long_float(t, LLVMGetOperand(v, 2), depth + 1);
		return which->kind == PLAIN && yes != NULL && no != NULL ? nir_bcsel(b, which->def, yes, no) : NULL;
	}
	if (LLVMGetInstructionOpcode(v) != LLVMFPExt)
		return NULL;
	struct value *from = get(t, LLVMGetOperand(v, 0));
	if (from->kind != PLAIN || from->def->num_components != 1 || from->def->bit_size != 32)
		return NULL;
	nir_def *x = from->def, *power = nir_ushr_imm(b, nir_ishl_imm(b, x, 1), 24), *digits = nir_iand_imm(b, x, 0x7fffff);
	nir_def *longer = nir_bcsel(b, nir_ieq_imm(b, power, 255), nir_imm_int(b, 2047), nir_iadd_imm(b, power, 1023 - 127));
	nir_def *high = nir_ior(b, nir_ishl_imm(b, longer, 20), nir_ushr_imm(b, digits, 3)), *low = nir_ishl_imm(b, digits, 29);
	nir_def *nought = nir_ieq_imm(b, power, 0);
	high = nir_ior(b, nir_bcsel(b, nought, nir_imm_int(b, 0), high), nir_iand_imm(b, x, 0x80000000));
	return nir_vec2(b, nir_bcsel(b, nought, nir_imm_int(b, 0), low), high);
}

/* The bytes of a constant text, with the nought at its end. NULL: it is none */
static const char *
text_of(LLVMValueRef v, size_t *bytes)
{
	while (LLVMIsAConstantExpr(v) != NULL && (LLVMGetConstOpcode(v) == LLVMGetElementPtr || LLVMGetConstOpcode(v) == LLVMBitCast)) {
		for (int k = 1; k < LLVMGetNumOperands(v); k++)
			if (LLVMIsAConstantInt(LLVMGetOperand(v, k)) == NULL || LLVMConstIntGetZExtValue(LLVMGetOperand(v, k)) != 0)
				return NULL;
		v = LLVMGetOperand(v, 0);
	}
	LLVMValueRef first = LLVMIsAGlobalVariable(v) != NULL ? LLVMGetInitializer(v) : NULL;
	if (first == NULL)
		return NULL;
	if (LLVMIsAConstantAggregateZero(first) != NULL) {
		*bytes = 1;
		return "";
	}
	size_t length;
	if (LLVMIsAConstantDataSequential(first) == NULL || !LLVMIsConstantString(first))
		return NULL;
	const char *text = LLVMGetAsString(first, &length);
	*bytes = strnlen(text, length) + 1;
	return *bytes <= length ? text : NULL;
}

/* (the structure is "metal::os_log" to one of Metal's compilers and "os_log" to another: two texts) */
static bool
is_log(LLVMValueRef global)
{
	LLVMTypeRef type = LLVMGlobalGetValueType(global);
	const char *called = LLVMGetTypeKind(type) == LLVMStructTypeKind ? LLVMGetStructName(type) : NULL;
	return called != NULL && strstr(called, "os_log") != NULL && LLVMCountStructElementTypes(type) == 2
		&& LLVMGetTypeKind(LLVMStructGetTypeAtIndex(type, 0)) == LLVMPointerTypeKind && LLVMGetTypeKind(LLVMStructGetTypeAtIndex(type, 1)) == LLVMPointerTypeKind;
}

/* The number of a log for text, from 1 on, or 0: the variable is none. All of the modules' get theirs at the first question: a call in a loop may write
 * to a log that is named only further on. Those that there is no room for have one number together, which print_line() does not know. */
unsigned
log_of(struct translator *t, LLVMValueRef global)
{
	if (!is_log(global))
		return 0;
	for (unsigned k = 0; t->log_count == 0 && k <= t->linked_count; k++)
		for (LLVMValueRef v = LLVMGetFirstGlobal(k == 0 ? t->module : t->linked[k - 1]); v != NULL && t->log_count < AIR_LOGS; v = LLVMGetNextGlobal(v))
			if (is_log(v))
				t->logs[t->log_count++] = v;
	unsigned k = 0;
	while (k < t->log_count && t->logs[k] != global)
		k++;
	return k + 1;
}

/* Whether a pointer is one of several logs, whichever way the function came */
bool
chooses_log(struct translator *t, LLVMValueRef pointer, unsigned depth)
{
	if (LLVMIsAGlobalVariable(pointer) != NULL)
		return log_of(t, pointer) != 0;
	if (depth == 8)
		return false;
	if (LLVMIsASelectInst(pointer) != NULL)
		return chooses_log(t, LLVMGetOperand(pointer, 1), depth + 1) && chooses_log(t, LLVMGetOperand(pointer, 2), depth + 1);
	if (LLVMIsAPHINode(pointer) != NULL) {
		/* (one way in is enough: what may point to a log points to nothing else) */
		for (unsigned k = 0; k < LLVMCountIncoming(pointer); k++)
			if (chooses_log(t, LLVMGetIncomingValue(pointer, k), depth + 1))
				return true;
		return false;
	}
	struct hash_entry *entry = LLVMIsAArgument(pointer) != NULL && LLVMGetTypeKind(LLVMTypeOf(pointer)) == LLVMPointerTypeKind
		? _mesa_hash_table_search(t->values, pointer) : NULL;
	return entry != NULL && ((struct value *)entry->data)->kind == PLAIN;
}

enum { CHOSEN = -2 };                           /* a kind that is chosen while running */

/* Which kind of a line a member of metal::os_log writes, in the numbers of os_log_type_t, CHOSEN, or -1; `arguments`: where those of the text begin */
static int
kind_of(LLVMValueRef call, const char *name, unsigned *arguments)
{
	static const struct { const char *member; int kind; } members[] = {
		{ "os_log3logE", 0 }, { "os_log8log_infoE", 1 }, { "os_log9log_debugE", 2 }, { "os_log9log_errorE", 16 }, { "os_log9log_faultE", 17 },
	};
	*arguments = 3;
	for (unsigned k = 0; k < ARRAY_SIZE(members); k++)
		if (strstr(name, members[k].member) != NULL)
			return members[k].kind;
	*arguments = 4;
	if (strstr(name, "os_log13log_with_typeE") == NULL || LLVMGetNumArgOperands(call) < 4)
		return -1;
	return LLVMIsAConstantInt(LLVMGetOperand(call, 1)) == NULL ? CHOSEN : (int)LLVMConstIntGetZExtValue(LLVMGetOperand(call, 1));
}

/* A call that writes text. NULL, or why its text goes nowhere: then nothing was written for it. */
const char *
print_line(struct translator *t, LLVMValueRef i, const char *name)
{
	nir_builder *b = &t->b;
	unsigned first;
	const int kind = kind_of(i, name, &first);
	const unsigned n = LLVMGetNumArgOperands(i);
	if (kind == -1 || n < first)
		return "a call of the log that is not known";
	size_t text_bytes = 0;
	const char *text = text_of(LLVMGetOperand(i, first - 2), &text_bytes);
	if (text == NULL)
		return "a text that is chosen while running";
	struct value *log = get(t, LLVMGetOperand(i, 0));
	if (t->failed || log->kind != PLAIN)
		return "a log that is not known";
	uint64_t which = 0;
	const bool one = known_number(log->def, &which);
	if (one ? which > t->log_count : t->log_count == AIR_LOGS)
		return "more logs than there is room for";
	struct value *chosen = kind == CHOSEN ? get(t, LLVMGetOperand(i, 1)) : NULL;
	nir_def *type = chosen != NULL && chosen->kind == PLAIN ? chosen->def : NULL;
	if (kind == CHOSEN && (type == NULL || type->num_components != 1 || type->bit_size != 32))
		return "a level that is chosen in a way that is not known";
	/* where each number goes, as whoever called the member laid them out: each at a multiple of its own size */
	uint64_t end = 0;
	for (unsigned k = first; k < n; k++) {
		uint64_t align = 1;
		const uint64_t size = size_of(LLVMTypeOf(LLVMGetOperand(i, k)), &align);
		if (size == 0)
			return "a number in a text of a type that is not written";
		end = (end + align - 1) / align * align + size;
	}
	LLVMValueRef said = LLVMGetOperand(i, first - 1);
	if (end > 4096 || text_bytes > 32768 || (LLVMIsAConstantInt(said) != NULL && LLVMConstIntGetZExtValue(said) != end))
		return "a text whose numbers lie in another way than is known";

	/* What is known of the line, for each log and each kind that it may be of. A log is two texts, or Metal's own (os_log_default), which has none, or
	 * the one that writes nothing. (In a library that was linked these two have contents, and what those are is Metal's.) */
	static const struct { int kind, level; } kinds[] = { { 0, 3 }, { 1, 2 }, { 2, 1 }, { 16, 4 }, { 17, 5 } }; /* os_log_type_t, and its MTLLogLevel */
	const unsigned count = kind == CHOSEN ? ARRAY_SIZE(kinds) : 1;
	nir_def *address = nir_imm_int(b, 0), *level = nir_imm_int(b, 3);
	bool any = false;
	for (unsigned l = 0; l < t->log_count; l++) {
		const char *called = name_of(t->logs[l]);
		const bool plain_log = strstr(called, "os_log_default") != NULL;
		if ((one && which != l + 1) || strstr(called, "os_log_disabled") != NULL)
			continue;
		LLVMValueRef names = LLVMGetInitializer(t->logs[l]);
		const char *texts[3] = { NULL, NULL, text };
		size_t bytes[3] = { 0, 0, text_bytes }, all = text_bytes;
		for (unsigned k = plain_log ? 2 : 0; k < 2; k++) {
			LLVMValueRef part = names != NULL ? LLVMGetAggregateElement(names, k) : NULL;
			if (part == NULL || (texts[k] = text_of(part, &bytes[k])) == NULL || bytes[k] > 32768)
				return "a log whose names are not known";
			all += bytes[k];
		}
		for (unsigned k = 0; k < count; k++) {
			uint8_t *description = rzalloc_size(b->shader, sizeof(struct v3dc_print) + all);
			*(struct v3dc_print *)description = (struct v3dc_print){ .mark = V3DC_PRINT_MARK, .kind = (uint32_t)(kind == CHOSEN ? kinds[k].kind : kind),
										 .bytes = (uint32_t)end, .texts = plain_log ? 1 : 3, .text_bytes = (uint32_t)all };
			size_t at = sizeof(struct v3dc_print);
			for (unsigned p = plain_log ? 2 : 0; p < 3; at += bytes[p++])
				memcpy(description + at, texts[p], bytes[p]);
			struct value *table = table_of(t, description, (uint32_t)at);
			ralloc_free(description);
			if (table == NULL)
				return "more texts than a program has room for";
			nir_def *there = nir_iadd(b, address_of(t, table), table->def);
			if (type != NULL && k != 0) /* (what is none of the five counts as the first) */
				there = nir_bcsel(b, nir_ieq_imm(b, type, kinds[k].kind), there, address);
			address = one ? there : nir_bcsel(b, nir_ieq_imm(b, log->def, l + 1), there, address);
		}
		any = true;
	}
	if (!any)
		return NULL;
	for (unsigned k = 0; k < ARRAY_SIZE(kinds); k++) {
		if (type != NULL)
			level = nir_bcsel(b, nir_ieq_imm(b, type, kinds[k].kind), nir_imm_int(b, kinds[k].level), level);
		else if (kind == kinds[k].kind)
			level = nir_imm_int(b, kinds[k].level);
	}

	/* the numbers, before anything is written: one of them may be of a kind that is not */
	struct { nir_def *def; LLVMTypeRef type; uint64_t at; } *numbers = rzalloc_size(b->shader, (n - first + 1) * sizeof(*numbers));
	LLVMContextRef context = LLVMGetModuleContext(t->module);
	end = 0;
	for (unsigned k = first; k < n; k++) {
		LLVMValueRef v = LLVMGetOperand(i, k);
		LLVMTypeRef type = LLVMTypeOf(v);
		uint64_t align = 1;
		const uint64_t size = size_of(type, &align);
		numbers[k - first].at = end = (end + align - 1) / align * align;
		end += size;
		numbers[k - first].type = type;
		if (LLVMGetTypeKind(type) == LLVMDoubleTypeKind) {
			numbers[k - first].def = long_float(t, v, 0);
			numbers[k - first].type = LLVMVectorType(LLVMInt32TypeInContext(context), 2);
		} else {
			struct value *value = get(t, v);
			nir_def *start = value->kind == POINTER ? address_of(t, value) : NULL;
			if (start != NULL) {
				numbers[k - first].def = nir_vec2(b, nir_iadd(b, start, value->def), nir_imm_int(b, 0));
				numbers[k - first].type = LLVMVectorType(LLVMInt32TypeInContext(context), 2);
			} else if (value->kind == PLAIN) {
				numbers[k - first].def = value->def;
			}
		}
		if (numbers[k - first].def == NULL || t->failed)
			return "a number in a text that is none here";
	}

	const uint32_t line = 4 + (uint32_t)((end + 3) / 4 * 4);
	nir_def *to = of_the_draw(b, AIR_LOG_WORD);
	const enum gl_access_qualifier shared = ACCESS_COHERENT | ACCESS_VOLATILE;
	nir_block *look = new_block(t), *asked = new_block(t), *take = new_block(t), *room = new_block(t), *full = new_block(t), *on = new_block(t);
	nir_def *wanted = nir_ine_imm(b, to, 0);
	if (!one)
		wanted = nir_iand(b, wanted, nir_ine_imm(b, address, 0)); /* the log that writes nothing may be the one */
	nir_goto_if(b, look, t->inside != NULL ? nir_iand(b, wanted, t->inside) : wanted, on);
	b->cursor = nir_after_block(look);
	nir_def *head = nir_load_global(b, 3, 32, to, .align_mul = 16, .align_offset = 0, .access = shared);
	nir_goto_if(b, asked, nir_uge(b, level, nir_channel(b, head, 2)), on);
	b->cursor = nir_after_block(asked);
	nir_goto_if(b, take, nir_ult(b, nir_channel(b, head, 0), nir_channel(b, head, 1)), full);
	b->cursor = nir_after_block(take);
	nir_def *place = nir_global_atomic(b, 32, to, nir_imm_int(b, (int)line), .atomic_op = nir_atomic_op_iadd);
	nir_goto_if(b, room, nir_uge(b, nir_channel(b, head, 1), nir_iadd_imm(b, place, line)), full);
	b->cursor = nir_after_block(room);
	struct value where = { .kind = POINTER, .space = DEVICE_SPACE, .address = nir_iadd(b, to, place) };
	nir_store_global(b, address, where.address, .align_mul = 4, .align_offset = 0, .write_mask = 1, .access = shared);
	for (unsigned k = 0; k < n - first && !t->failed; k++) {
		where.def = nir_imm_int(b, (int)(4 + numbers[k].at));
		buffer_store(t, &where, numbers[k].def, numbers[k].type);
	}
	nir_goto(b, on);
	b->cursor = nir_after_block(full);
	nir_global_atomic(b, 32, nir_iadd_imm(b, to, 12), nir_imm_int(b, 1), .atomic_op = nir_atomic_op_iadd);
	nir_goto(b, on);
	b->cursor = nir_after_block(on);
	return NULL;
}

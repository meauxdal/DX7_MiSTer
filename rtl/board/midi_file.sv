// SPDX-License-Identifier: GPL-2.0-or-later
//
// Buffered Standard MIDI File player. Type 0 has one event stream, so
// a single parser can schedule it against the core's microsecond clock.
module midi_file #(
	parameter int ADDR_BITS = 15,
	parameter int CLK_HZ = 50_000_000
) (
	input  logic clk, reset,
	input  logic dl, wr,
	input  logic [26:0] addr,
	input  logic [7:0] data,
	input  logic stop, blocked, rx_full,
	input  logic [63:0] now_us,
	output logic tx, busy
);
	localparam int CAPACITY = 1 << ADDR_BITS;
	localparam int BIT_CYCLES = CLK_HZ / 31250;

	(* ramstyle = "M10K" *) logic [7:0] file_mem [0:CAPACITY-1];
	logic [ADDR_BITS:0] pos, read_pos, length, limit;
	logic [7:0] byte_in;
	logic dl_q, oversized, pending, cancelled, aborting;

	always_ff @(posedge clk) begin
		if (dl && wr && addr < 27'(CAPACITY)) file_mem[addr[ADDR_BITS-1:0]] <= data;
		byte_in <= file_mem[pos[ADDR_BITS-1:0]];
		read_pos <= pos;
	end

	typedef enum logic [4:0] {
		INIT_NOTES, IDLE, HEADER, CHUNK_ID, CHUNK_LENGTH,
		DELTA, MULTIPLY, DIVIDE, WAIT_EVENT, EVENT_STATUS, DATA_1, DATA_2,
		SEND_CHANNEL, META_TYPE, EVENT_LENGTH, TEMPO, SYSEX_START, SYSEX_DATA,
		CLEANUP, PEDAL_OFF, NOTE_READ, NOTE_CHECK, NOTE_OFF, DRAIN
	} state_t;
	state_t state;

	logic [3:0] header_byte;
	logic [31:0] field, chunk_id;
	logic [15:0] time_division;
	logic [14:0] divisor, fraction;
	logic smpte;
	logic [23:0] tempo, tempo_bytes;
	logic [63:0] deadline;
	logic [27:0] vlq, ticks;
	logic [1:0] vlq_bytes;
	logic [27:0] vlq_next;
	logic [51:0] work_value, multiplicand;
	logic [5:0] steps;
	logic [14:0] remainder;
	logic [15:0] trial;
	logic [51:0] quotient_next;
	logic [14:0] remainder_next;
	logic [32:0] end_pos;

	assign vlq_next = {vlq[20:0], byte_in[6:0]};
	assign trial = {remainder, work_value[51]};
	assign quotient_next = {work_value[50:0], trial >= {1'b0, divisor}};
	assign remainder_next = 15'(trial >= {1'b0, divisor} ? trial - {1'b0, divisor} : trial);
	assign end_pos = 33'(pos) + 33'd1 + {1'b0, field[23:0], byte_in};

	logic [7:0] running, message, first, second, meta_kind;
	logic [1:0] send_index;
	logic one_data, sysex_event, sysex_start, sysex_open;
	logic [27:0] bytes_left;

	assign one_data = message[7:5] == 3'b110;

	// Keep a count for repeated Note Ons. The DX7 can allocate at most
	// sixteen voices, so sixteen Note Offs suffice even after voice stealing.
	(* ramstyle = "M10K" *) logic [4:0] notes [0:2047];
	logic [15:0] touched;
	logic [10:0] cursor, note_addr;
	logic [4:0] note_count, note_value;
	logic note_write;
	logic [3:0] channel;
	assign channel = cursor[10:7];
	assign note_addr = state == SEND_CHANNEL ? {message[3:0], first[6:0]} : cursor;
	always_ff @(posedge clk) begin
		note_count <= notes[note_addr];
		if (note_write) notes[note_addr] <= note_value;
	end

	// A byte in flight always runs through its stop bit.
	logic [9:0] frame;
	logic [3:0] bits_left;
	logic [$clog2(BIT_CYCLES+1)-1:0] baud;
	logic send, sent, ready;
	logic [7:0] out_byte;
	assign ready = bits_left == 0;
	// Leave the next byte queued while the firmware has an unread byte.
	assign sent = send && ready && !rx_full && !reset;
	assign tx = ready || frame[0];

	always_ff @(posedge clk) begin
		if (reset) bits_left <= 0;
		else if (sent) begin
			frame <= {1'b1, out_byte, 1'b0};
			bits_left <= 10;
			baud <= $bits(baud)'(BIT_CYCLES - 1);
		end else if (!ready) begin
			if (baud != 0) baud <= baud - 1'b1;
			else begin
				frame <= {1'b1, frame[9:1]};
				bits_left <= bits_left - 1'b1;
				baud <= $bits(baud)'(BIT_CYCLES - 1);
			end
		end
	end

	logic interrupt_play, read_byte, have_byte, last_message_byte;
	assign interrupt_play = aborting || stop || dl || blocked;
	assign have_byte = pos < limit && read_pos == pos;
	assign last_message_byte = send_index == (one_data ? 2'd1 : 2'd2);

	always_comb begin
		case (state)
			HEADER, CHUNK_ID, CHUNK_LENGTH, DELTA, EVENT_STATUS, DATA_1, DATA_2,
			META_TYPE, EVENT_LENGTH, TEMPO, SYSEX_DATA: read_byte = 1;
			default: read_byte = 0;
		endcase

		send = 0;
		out_byte = 0;
		case (state)
			SEND_CHANNEL: begin
				send = 1;
				case (send_index)
					0: out_byte = message;
					1: out_byte = first;
					default: out_byte = second;
				endcase
			end
			SYSEX_START: begin
				send = !interrupt_play;
				out_byte = 8'hF0;
			end
			SYSEX_DATA: begin
				send = !interrupt_play && have_byte && (!byte_in[7] || byte_in == 8'hF7);
				out_byte = byte_in;
			end
			CLEANUP: begin
				send = sysex_open;
				out_byte = 8'hF7;
			end
			PEDAL_OFF: begin
				send = 1;
				case (send_index)
					0: out_byte = {4'hB, channel};
					1: out_byte = 8'd64;
					default: out_byte = 0;
				endcase
			end
			NOTE_OFF: begin
				send = 1;
				case (send_index)
					0: out_byte = {4'h8, channel};
					1: out_byte = {1'b0, cursor[6:0]};
					default: out_byte = 0;
				endcase
			end
			default: ;
		endcase

		note_write = 0;
		note_value = 0;
		if (!reset) begin
			if (state == INIT_NOTES) note_write = 1;
			else if (state == SEND_CHANNEL && sent && last_message_byte) begin
				case (message[7:4])
					4'h8, 4'h9: begin
						note_write = 1;
						if (message[7:4] == 4'h9 && second != 0)
							note_value = note_count == 16 ? note_count : note_count + 1'b1;
						else note_value = note_count == 0 ? 5'd0 : note_count - 1'b1;
					end
					default: ;
				endcase
			end else if (state == NOTE_OFF && sent && send_index == 2) begin
				note_write = 1;
				note_value = note_count - 1'b1;
			end
		end
	end

	// Cursor advancement is shared by an empty key and its final Note Off.
	task automatic next_note;
		if (cursor == 11'h7FF) state <= DRAIN;
		else begin
			cursor <= cursor + 1'b1;
			state <= cursor[6:0] == 7'h7F ? CLEANUP : NOTE_READ;
		end
	endtask

	assign busy = state != IDLE && state != INIT_NOTES;

	always_ff @(posedge clk) begin
		dl_q <= dl;
		if (reset) begin
			state <= INIT_NOTES;
			cursor <= 0;
			length <= 0;
			pending <= 0;
			cancelled <= dl;
			oversized <= 0;
			aborting <= 0;
			sysex_open <= 0;
			touched <= 0;
		end else begin
			if (dl && !dl_q) begin
				length <= 0;
				oversized <= 0;
				cancelled <= 0;
				pending <= 0;
			end
			if (dl && wr) begin
				if (addr >= 27'(CAPACITY)) oversized <= 1;
				else length <= addr[ADDR_BITS:0] + 1'b1;
			end
			if (!dl && dl_q && !oversized && !cancelled && length != 0) pending <= 1;
			if (stop) begin
				pending <= 0;
				if (dl) cancelled <= 1;
			end
			if (busy && interrupt_play) aborting <= 1;

			if (busy && interrupt_play && state < CLEANUP && state != SEND_CHANNEL) begin
				cursor <= 0;
				state <= CLEANUP;
			end else if (read_byte && pos >= limit) begin
				cursor <= 0;
				state <= CLEANUP;
			end else if (!read_byte || have_byte) begin
				if (read_byte) pos <= pos + 1'b1;
				case (state)
					INIT_NOTES: begin
						cursor <= cursor + 1'b1;
						if (cursor == 11'h7FF) state <= IDLE;
					end
					IDLE: if (pending && !dl && !stop && !blocked) begin
						pending <= 0;
						aborting <= 0;
						pos <= 0;
						limit <= length;
						header_byte <= 0;
						state <= HEADER;
					end
					HEADER: begin
						header_byte <= header_byte + 1'b1;
						case (header_byte)
							0, 1, 2, 3: if (byte_in != 8'(32'h4D546864 >> (8 * (3 - header_byte))))
								state <= CLEANUP;
							4, 5, 6, 7: field <= {field[23:0], byte_in};
							8, 9, 10: if (byte_in != 0) state <= CLEANUP;
							11: if (byte_in != 1) state <= CLEANUP;
							12: time_division[15:8] <= byte_in;
							13: begin
								time_division[7:0] <= byte_in;
								if (field < 6 || {1'b0, field} + 33'd8 > 33'(limit)) state <= CLEANUP;
								else begin
									pos <= ADDR_BITS'(field) + (ADDR_BITS+1)'(8);
									header_byte <= 0;
									state <= CHUNK_ID;
								end
							end
							default: ;
						endcase
					end
					CHUNK_ID: begin
						chunk_id <= {chunk_id[23:0], byte_in};
						header_byte <= header_byte + 1'b1;
						if (header_byte == 3) state <= CHUNK_LENGTH;
					end
					CHUNK_LENGTH: begin
						field <= {field[23:0], byte_in};
						header_byte <= header_byte + 1'b1;
						if (header_byte == 7) begin
							if (end_pos > 33'(limit)) state <= CLEANUP;
							else if (chunk_id != 32'h4D54726B) begin
								pos <= end_pos[ADDR_BITS:0];
								header_byte <= 0;
								state <= CHUNK_ID;
							end else begin
								limit <= end_pos[ADDR_BITS:0];
								deadline <= now_us;
								fraction <= 0;
								vlq <= 0;
								vlq_bytes <= 0;
								running <= 0;
								smpte <= time_division[15];
								state <= DELTA;
								if (!time_division[15]) begin
									tempo <= 500000;
									divisor <= time_division[14:0];
									if (time_division == 0) state <= CLEANUP;
								end else begin
									tempo <= time_division[15:8] == 8'hE3 ? 24'd1001000 : 24'd1000000;
									case (time_division[15:8])
										8'hE8: divisor <= 15'd24 * time_division[7:0];
										8'hE7: divisor <= 15'd25 * time_division[7:0];
										8'hE3, 8'hE2: divisor <= 15'd30 * time_division[7:0];
										default: state <= CLEANUP;
									endcase
									if (time_division[7:0] == 0) state <= CLEANUP;
								end
							end
						end
					end
					DELTA, EVENT_LENGTH: begin
						vlq <= vlq_next;
						vlq_bytes <= vlq_bytes + 1'b1;
						if (byte_in[7]) begin
							if (vlq_bytes == 3) state <= CLEANUP;
						end else begin
							vlq <= 0;
							vlq_bytes <= 0;
							if (state == DELTA) begin
								ticks <= vlq_next;
								multiplicand <= 52'(tempo);
								work_value <= 52'(fraction);
								steps <= 28;
								state <= vlq_next == 0 ? WAIT_EVENT : MULTIPLY;
							end else if (33'(pos) + 33'd1 + 33'(vlq_next) > 33'(limit)) state <= CLEANUP;
							else if (sysex_event && (sysex_start || sysex_open)) begin
								bytes_left <= vlq_next;
								if (sysex_start) state <= SYSEX_START;
								else state <= vlq_next == 0 ? DELTA : SYSEX_DATA;
							end else if (!sysex_event && meta_kind == 8'h2F) state <= CLEANUP;
							else if (!sysex_event && meta_kind == 8'h51 && vlq_next == 3 && !smpte) begin
								bytes_left <= 3;
								state <= TEMPO;
							end else begin
								pos <= pos + 1'b1 + vlq_next[ADDR_BITS:0];
								state <= DELTA;
							end
						end
					end
					// Add delta * tempo / division to the previous deadline.
					// Retain the fractional remainder across events and tempo changes.
					MULTIPLY: begin
						if (ticks[0]) work_value <= work_value + multiplicand;
						ticks <= ticks >> 1;
						multiplicand <= multiplicand << 1;
						steps <= steps - 1'b1;
						if (steps == 1) begin
							steps <= 52;
							remainder <= 0;
							state <= DIVIDE;
						end
					end
					DIVIDE: begin
						work_value <= quotient_next;
						remainder <= remainder_next;
						steps <= steps - 1'b1;
						if (steps == 1) begin
							deadline <= deadline + 64'(quotient_next);
							fraction <= remainder_next;
							state <= WAIT_EVENT;
						end
					end
					WAIT_EVENT: if (now_us > deadline || (now_us == deadline && fraction == 0))
						state <= EVENT_STATUS;
					EVENT_STATUS: begin
						sysex_event <= byte_in == 8'hF0 || byte_in == 8'hF7;
						sysex_start <= byte_in == 8'hF0;
						if (byte_in == 8'hFF) begin
							running <= 0;
							state <= META_TYPE;
						end else if (byte_in == 8'hF7 || (byte_in == 8'hF0 && !sysex_open)) begin
							running <= 0;
							state <= EVENT_LENGTH;
						end else if (sysex_open || byte_in >= 8'hF0 || (!byte_in[7] && running == 0)) begin
							state <= CLEANUP;
						end else if (byte_in[7]) begin
							message <= byte_in;
							running <= byte_in;
							state <= DATA_1;
						end else begin
							message <= running;
							first <= byte_in;
							send_index <= 0;
							state <= running[7:5] == 3'b110 ? SEND_CHANNEL : DATA_2;
						end
					end
					DATA_1: begin
						first <= byte_in;
						send_index <= 0;
						if (byte_in[7]) state <= CLEANUP;
						else state <= one_data ? SEND_CHANNEL : DATA_2;
					end
					DATA_2: begin
						second <= byte_in;
						send_index <= 0;
						state <= byte_in[7] ? CLEANUP : SEND_CHANNEL;
					end
					SEND_CHANNEL: if (sent) begin
						if (last_message_byte) begin
							if ((message[7:4] == 4'h9 && second != 0) ||
							    (message[7:4] == 4'hB && first == 8'd64 && second != 0))
								touched[message[3:0]] <= 1;
							state <= DELTA;
						end else send_index <= send_index + 1'b1;
					end
					META_TYPE: begin
						meta_kind <= byte_in;
						state <= EVENT_LENGTH;
					end
					TEMPO: begin
						tempo_bytes <= {tempo_bytes[15:0], byte_in};
						bytes_left <= bytes_left - 1'b1;
						if (bytes_left == 1) begin
							tempo <= {tempo_bytes[15:0], byte_in};
							state <= {tempo_bytes[15:0], byte_in} == 0 ? CLEANUP : DELTA;
						end
					end
					SYSEX_START: if (sent) begin
						sysex_open <= 1;
						state <= bytes_left == 0 ? DELTA : SYSEX_DATA;
					end
					SYSEX_DATA: begin
						if (!send) state <= CLEANUP;
						else if (!sent) pos <= pos;
						else begin
							bytes_left <= bytes_left - 1'b1;
							if (byte_in == 8'hF7) sysex_open <= 0;
							if (bytes_left == 1) state <= DELTA;
							else if (byte_in == 8'hF7) state <= CLEANUP;
						end
					end
					CLEANUP: begin
						if (sysex_open) begin
							if (sent) sysex_open <= 0;
						end else if (touched[channel]) begin
							touched[channel] <= 0;
							send_index <= 0;
							state <= PEDAL_OFF;
						end else if (channel == 15) state <= DRAIN;
						else cursor <= {channel + 4'd1, 7'b0};
					end
					PEDAL_OFF: if (sent) begin
						if (send_index == 2) state <= NOTE_READ;
						else send_index <= send_index + 1'b1;
					end
					NOTE_READ: state <= NOTE_CHECK;
					NOTE_CHECK: begin
						send_index <= 0;
						if (note_count == 0) next_note();
						else state <= NOTE_OFF;
					end
					NOTE_OFF: if (sent) begin
						if (send_index != 2) send_index <= send_index + 1'b1;
						else if (note_count == 1) next_note();
						else state <= NOTE_READ;
					end
					DRAIN: if (ready) begin
						cursor <= 0;
						state <= IDLE;
					end
					default: state <= INIT_NOTES;
				endcase
			end
		end
	end
endmodule

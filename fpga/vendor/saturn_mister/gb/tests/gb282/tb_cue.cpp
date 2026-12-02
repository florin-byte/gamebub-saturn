#include "Vgb_cue_toc.h"
#include "verilated.h"
#include <cstdint>
#include <fstream>
#include <iostream>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

struct Bench {
    Vgb_cue_toc dut;
    std::map<unsigned, uint32_t> memory, writes;
    unsigned header_writes = 0;
    void tick() {
        dut.clk = 0; dut.eval();
        dut.clk = 1; dut.eval();
        if (dut.toc_we) {
            memory[dut.toc_wa] = dut.toc_wd;
            writes[dut.toc_wa] = dut.toc_wd;
            if (dut.toc_wa == 0) ++header_writes;
        }
    }
    void ready() {
        for (unsigned i=0; i<1000; ++i) {
            if (dut.rdy) return;
            tick();
        }
        throw std::runtime_error("rdy timeout");
    }
    void load(const std::vector<unsigned>& bytes, unsigned pad) {
        dut.start = 1; tick(); dut.start = 0;
        writes.clear(); header_writes = 0;
        if (dut.valid || dut.ok) throw std::runtime_error("start did not clear valid/ok");
        for (size_t i=0; i<bytes.size(); i+=4) {
            ready();
            uint32_t word = 0;
            for (unsigned j=0; j<4; ++j)
                word |= uint32_t(i+j<bytes.size() ? bytes[i+j] : pad) << (j*8);
            dut.data = word; dut.stb = 1; tick(); dut.stb = 0;
            // Never reuse rdy from the acceptance cycle of stb.
            tick(); ready();
        }
        ready(); dut.stop = 1; tick(); dut.stop = 0;
        tick(); ready();
    }
    void finish(unsigned sectors) {
        dut.sectors = sectors; dut.fin = 1; tick(); dut.fin = 0;
        tick(); tick(); tick(); ready();
    }
};

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    if (argc != 2) return 2;
    std::ifstream input(argv[1]);
    unsigned count;
    if (!(input >> count)) return 2;
    Bench b;
    b.dut.rst=1; b.tick(); b.dut.rst=0; b.tick();
    unsigned valid_count=0, rejected_count=0, failed_sheets=0, failed_runs=0;
    for (unsigned c=0; c<count; ++c) {
        std::string name;
        unsigned sectors, valid, size, words;
        input >> name >> sectors >> valid >> size >> words;
        std::vector<unsigned> bytes(size);
        for (auto& byte:bytes) input >> byte;
        std::map<unsigned,uint32_t> expected;
        for (unsigned i=0; i<words; ++i) {
            unsigned address; uint32_t value;
            input >> address >> value; expected[address]=value;
        }
        if (!input) return 2;
        valid ? ++valid_count : ++rejected_count;
        bool sheet_failed=false;
        for (unsigned pad : {0u,255u}) {
            bool failed=false;
            auto check = [&](const std::string& field, uint32_t want, uint32_t got) {
                if (want==got) return;
                if (!failed) std::cout << "FAIL " << name << " pad=0x" << std::hex << pad
                    << " " << field << " expected=0x" << want << " actual=0x" << got << std::dec << '\n';
                failed=true;
            };
            try {
                // The same device and TOC memory survive every sheet: start alone
                // must discard parser state, even after a rejected/99-track sheet.
                b.load(bytes,pad);
                check("valid", valid, b.dut.valid);
                check("ok before fin", 0, b.dut.ok);
                b.finish(sectors);
                check("ok", valid, b.dut.ok);
                if (valid) {
                    for (auto [address,value]:expected) {
                        check("word " + std::to_string(address) + " written", 1, b.writes.count(address));
                        check("word " + std::to_string(address),value,b.memory[address]);
                    }
                    check("write address count",expected.size(),b.writes.size());
                    check("header writes",1,b.header_writes);
                } else check("word 0 writes",0,b.header_writes);
                auto previous = b.memory;
                b.writes.clear(); b.header_writes=0;
                b.finish(sectors);
                check("repeated fin ok",valid,b.dut.ok);
                if (valid) {
                    check("repeated fin header writes",1,b.header_writes);
                    check("repeated fin word count",2,b.writes.size());
                    for (auto [address,value]:expected)
                        check("repeated fin word " + std::to_string(address),value,b.memory[address]);
                    check("repeated fin unchanged",1,previous==b.memory);
                } else check("repeated fin word 0 writes",0,b.header_writes);
            } catch (const std::exception& e) {
                std::cout << "FAIL " << name << " pad=" << pad << " " << e.what() << '\n';
                failed=true;
            }
            if (failed) { ++failed_runs; sheet_failed=true; }
        }
        if (sheet_failed) ++failed_sheets;
    }
    std::cout << "SUMMARY valid=" << valid_count << " rejected=" << rejected_count
        << " failed_sheets=" << failed_sheets << " failed_runs=" << failed_runs
        << " runs=" << count*2 << '\n';
    return failed_runs ? 1 : 0;
}

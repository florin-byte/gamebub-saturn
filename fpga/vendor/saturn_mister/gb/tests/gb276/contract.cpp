// GB-276: pin-level timing and DQ gate, with deterministic client traffic.
#include "Vtb_timing.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <climits>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <map>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>
using U = uint64_t;
struct Beat { U due; uint16_t value; unsigned mask=0; };
struct Memory {
    std::vector<uint16_t> words = std::vector<uint16_t>(4*8192*512);
    std::array<unsigned,4> row{};
    std::deque<Beat> beats;
    Memory() { for(unsigned i=0;i<words.size();++i) words[i]=uint16_t((i*7919)^(i>>8)^0xa517); }
    unsigned index(unsigned b, unsigned a) const { return (b*8192+row[b])*512+(a&(b<2?255:511)); }
    uint16_t input(U c) const { for(auto x:beats) if(x.due==c) return x.value; return 0; }
    bool driving(U c) const { for(auto x:beats) if(x.due==c+1 && x.mask!=3) return true; return false; }
    void command(U c,unsigned cmd,unsigned b,unsigned a,unsigned mask,unsigned data) {
        while(!beats.empty() && beats.front().due<c) beats.pop_front();
        // CL3 output after the third edge; the FPGA samples it on the next edge.
        // DQM read latency is two edges, also followed by the input sampling edge.
        for(auto &x:beats) if(x.due==c+3) {
            x.mask=mask;
            if(mask&1) x.value&=0xff00;
            if(mask&2) x.value&=0x00ff;
        }
        unsigned i=index(b,a);
        if(cmd==3) row[b]=a;
        if(cmd==4) {
            if(!(mask&1)) words[i]=(words[i]&0xff00)|(data&255);
            if(!(mask&2)) words[i]=(words[i]&255)|(data&0xff00);
        }
        if(cmd==5) { beats.push_back({c+4,words[i]}); beats.push_back({c+5,words[i^1]}); }
    }
};
struct Metrics {
    std::map<std::string,int> min;
    std::set<std::tuple<int,int,int,int>> adj;
    void sample(const std::string &s,int v) { if(!min.count(s)||v<min[s]) min[s]=v; }
};
struct Protocol {
    std::array<int64_t,4> act{}, pre{}, lastwrite{};
    std::array<bool,4> open{};
    int64_t refresh=-1;
    Metrics &m;
    Protocol(Metrics &v):m(v) { act.fill(-1);pre.fill(-1);lastwrite.fill(-1); }
    void command(U c,unsigned cmd,unsigned b,unsigned a) {
        int64_t t=c;
        if(cmd==7) return;
        if(refresh>=0) { m.sample("RFC",int(t-refresh)); refresh=-1; }
        if(cmd==3) {
            if(open[b]) throw std::runtime_error("ACT to open bank="+std::to_string(b));
            if(act[b]>=0) m.sample("RC",int(t-act[b]));
            if(pre[b]>=0) m.sample("RP",int(t-pre[b]));
            if(lastwrite[b]>=0) m.sample("DAL",int(t-lastwrite[b]));
            act[b]=t;open[b]=true;
        } else if(cmd==4||cmd==5) {
            if(!open[b]) throw std::runtime_error("CAS to closed bank="+std::to_string(b));
            m.sample("RCD",int(t-act[b]));
            if(cmd==4) lastwrite[b]=t;
            if(a&0x400) {
                // AP earliest start: end of BL2 read, or tWR after single write.
                pre[b]=t+2;
                m.sample("RAS",int(pre[b]-act[b]));open[b]=false;
            }
        } else if(cmd==2) {
            for(unsigned k=0;k<4;++k) if((a&0x400)||k==b) {
                if(open[k]) m.sample("RAS",int(t-act[k]));
                pre[k]=t;open[k]=false;
            }
        } else if(cmd==1) {
            for(unsigned k=0;k<4;++k) {
                if(open[k]) throw std::runtime_error("REF with open bank="+std::to_string(k));
                if(pre[k]>=0) m.sample("RP",int(t-pre[k]));
            }
            refresh=t;
        }
    }
};
struct Request { bool we; unsigned addr, data, be; };
struct Vdp { unsigned wa=0,wb=0; U da=0,db=0; unsigned aa=0,ab=0; };
struct Runner {
    Vtb_timing d;
    Memory mem;
    Metrics metrics;
    Protocol protocol{metrics};
    bool before;
    std::set<std::tuple<int,int,int,int>> reference_adj;
    unsigned seed=276, rng=276, scenario=0;
    U cycle=0, active=0, reads=0,writes=0,acks=0,scsp_reads=0,vdp_reads=0;
    // GB276_MEASURE=1: throughput measurement, not a check. Both variants get a 32-bit read of bank 2
    // whenever the port is free; accepted reads are counted per scenario kind (first half of the run).
    bool meas=std::getenv("GB276_MEASURE")!=nullptr; U kind_acks[8]={0,0,0,0,0,0,0,0};
    U scsp_start=0, scsp_max=0;
    unsigned scsp_expect=0;
    bool scsp_pending=false;
    std::deque<unsigned> gen_expected;
    // GB-279: accepted generic reads wait here for their READ at the pins; a READ without auto-precharge starts
    // a long read (three more READs, the next pairs of the group of eight words, wrapping).
    struct GenRead { unsigned index; bool lng; };
    std::deque<GenRead> gen_reads;
    std::deque<unsigned> gen_flags;
    unsigned long_left=0, long_base=0; U long_reads=0, kind_words[8]={0,0,0,0,0,0,0,0};
    int long_mode=std::getenv("GB279_LONG")?std::atoi(std::getenv("GB279_LONG")):2;   // 0 never, 1 always, 2 mixed
    std::deque<Request> gen_writes, scsp_writes;
    std::array<std::deque<unsigned>,4> vdp_expected;
    std::deque<unsigned> scsp_expected;
    Vdp captured, served;
    int last_driver=0,last_slot=0;
    U last_drive_cycle=0;
    std::deque<std::string> history;
    Runner(bool old):before(old) { d.init=1;d.core_ce=1;d.g2_en=1;d.clk=0;d.eval(); }
    unsigned random() { rng^=rng<<13;rng^=rng>>17;rng^=rng<<5;return rng; }
    [[noreturn]] void fail(const std::string &s) {
        std::printf("FAIL variant=%s scenario=%u seed=%u cycle=%llu slot=%u wr_a=%02x wr_b=%02x rd_a=%u rd_b=%u g_req=%u g_we=%u g_addr=%06x ch2rd=%u ch2wr=%u ce=%u g2=%u: %s\n",
            before?"before":"after",scenario,seed,(unsigned long long)cycle,d.slot,d.wr_a,d.wr_b,d.rd_a,d.rd_b,d.g_req,d.g_we,d.g_addr,d.ch2rd,d.ch2wr,d.core_ce,d.g2_en,s.c_str());
        for(auto &x:history) std::puts(x.c_str());
        throw std::runtime_error(s);
    }
    void edge() {
        ++cycle;d.clk=0;d.dq_in=mem.input(cycle);d.eval();
        unsigned sl=d.slot, adv=d.advance;
        bool gr=d.gen_read,sr=d.scsp_read,sw=d.scsp_write,gw=d.gen_write,glr=d.gen_lread;
        bool pv=d.pub_vdp,ps=d.pub_scsp;unsigned pi=d.pub_idx;
        if(d.transfer) served=captured;
        if(d.capture) captured={d.wr_a,d.wr_b,d.din_a,d.din_b,d.addr_a0,d.addr_b0};
        if(adv) ++active;
        d.clk=1;d.eval();
        unsigned cmd=d.cs?7:((d.ras<<2)|(d.cas<<1)|d.we);
        if(cmd!=7) {
            char buf[240];std::snprintf(buf,sizeof buf,"CMD cycle=%llu slot=%u cmd=%u bank=%u addr=%04x oe=%u dqm=%u data=%04x wr_h=%u vdp_wr=%u",
                (unsigned long long)cycle,sl,cmd,d.bank,d.addr,d.oe,d.mask,d.data,d.write_half,d.write_epoch);
            history.emplace_back(buf);if(history.size()>24) history.pop_front();
        }
        try { protocol.command(cycle,cmd,d.bank,d.addr); }
        catch(const std::exception &e) { fail(e.what()); }
        // Validate the pin payload against accepted input transactions.
        if(d.g_ack) {
            ++acks; if(scenario<128) ++kind_acks[scenario%8];
            if(d.g_we) gen_writes.push_back({true,d.g_addr,d.g_wdata,d.g_be});
            else {
                unsigned b=((d.g_addr>>23)&1)?0:2;b|=(d.g_addr>>22)&1;
                unsigned i=(b*8192+((d.g_addr>>9)&8191))*512+(d.g_addr&(b<2?255:511));
                gen_reads.push_back({i,bool(d.g_long)});
            }
        }
        if(cmd==4) {
            ++writes;
            if(!d.oe) fail("WRITE without FPGA DQ driver");
            unsigned expdata=0, expbe=0, expindex=0;
            if(gw||sw) {
                auto &q=gw?gen_writes:scsp_writes;
                if(q.empty()) fail("WRITE without client transaction");
                auto r=q.front();q.pop_front();expdata=r.data;expbe=r.be;
                unsigned b=gw?(2+((r.addr>>22)&1)):3;
                unsigned row=gw?((r.addr>>9)&8191):(0x1c00+((r.addr>>9)&1023));
                expindex=(b*8192+row)*512+(r.addr&511);
            } else {
                bool b=served.wa==0;unsigned mask=b?served.wb:served.wa;
                U data=b?served.db:served.da;
                unsigned word=((sl>>3)*2)+(sl%8==5);
                expdata=(data>>(48-16*word))&65535;expbe=(mask>>(6-2*word))&3;
                // VDP2 write block = addr[17:3]; four consecutive x16 words.
                unsigned a=b?served.ab:served.aa;
                expindex=(unsigned(b)*8192+((a>>8)&511))*512+((a&252)+word);
                // The old design emits masked writes in the unused half.
                if(!before && !(mask & ((sl&8)?15:240))) fail("VDP2 WRITE in disabled half");
            }
            unsigned gotindex=mem.index(d.bank,d.addr);
            if(d.data!=expdata || d.mask!=(expbe^3) || gotindex!=expindex)
                fail("WRITE payload/address/byte-enable mismatch got="+std::to_string(gotindex)+" expected="+std::to_string(expindex));
        }
        if(cmd==5) {
            unsigned i=mem.index(d.bank,d.addr);
            if(sr) { scsp_expected.push_back(mem.words[i]);++scsp_reads; }
            else if(gr) {
                if(long_left) fail("generic READ inside a long read");
                if(gen_reads.empty()) fail("generic READ without an accepted request");
                auto q=gen_reads.front();gen_reads.pop_front();
                if(i!=q.index) fail("generic READ address mismatch");
                bool lng=!(d.addr&0x400);
                if(lng && !q.lng) fail("long read that was not asked for");
                if(lng) {long_left=3;long_base=i;++long_reads;}
                gen_expected.push_back(mem.words[i]);gen_expected.push_back(mem.words[i^1]);
                gen_flags.push_back(lng);gen_flags.push_back(lng);
            } else if(glr) {
                if(!long_left) fail("long READ without a long read");
                unsigned n=4-long_left, want=(long_base&~7u)|((((long_base&7)>>1)+n)&3)<<1|(long_base&1);
                if(i!=want) fail("long READ address mismatch");
                if(bool(d.addr&0x400)!=(long_left==1)) fail("long READ auto-precharge on the wrong READ");
                --long_left;
                gen_expected.push_back(mem.words[i]);gen_expected.push_back(mem.words[i^1]);
                gen_flags.push_back(1);gen_flags.push_back(1);
            } else {
                unsigned ix=d.bank*2+(sl>>3);
                vdp_expected[ix].push_back((unsigned(mem.words[i])<<16)|mem.words[i^1]);
            }
        }
        mem.command(cycle,cmd,d.bank,d.addr,d.mask,d.data);
        bool md=mem.driving(cycle);
        if(md && d.oe) fail("DQ contention: FPGA and SDRAM drive together (CL3, BL2)");
        int driver=d.oe?1:(md?2:0);
        if(driver) {
            if(last_driver && last_driver!=driver)
                {
                auto pattern=std::make_tuple(last_driver,int(std::min<U>(cycle-last_drive_cycle,32)),last_slot,int(sl));
                metrics.adj.insert(pattern);
                // A change of driver with two or more undriven clocks in between is not a turnaround risk:
                // only new patterns with a gap of 1 (back to back) or 2 (one idle clock) stop the run.
                if(!before && !reference_adj.count(pattern) && std::get<1>(pattern)<=2)
                    fail("new DQ adjacency direction="+std::to_string(last_driver)+
                         " gap="+std::to_string(cycle-last_drive_cycle)+
                         " slots="+std::to_string(last_slot)+"->"+std::to_string(sl)+
                         " previous_drive_cycle="+std::to_string(last_drive_cycle));
            }
            last_driver=driver;last_drive_cycle=cycle;last_slot=sl;
        }
        if(d.g_rvalid) {
            if(gen_expected.empty() || d.g_rdata!=gen_expected.front()) fail("generic read value/order mismatch");
            gen_expected.pop_front();++reads; if(scenario<128) ++kind_words[scenario%8];
            if(!before && unsigned(d.g_rlong)!=gen_flags.front()) fail("g_rlong does not match the READ");
            gen_flags.pop_front();
        }
        if(pv) {
            if(vdp_expected[pi].empty()) fail("VDP2 publish without READ");
            unsigned got=pi==0?d.dout_a0:pi==1?d.dout_a1:pi==2?d.dout_b0:d.dout_b1;
            if(got!=vdp_expected[pi].front()) fail("VDP2 read value mismatch");
            vdp_expected[pi].pop_front();++vdp_reads;
        }
        if(ps) {
            if(scsp_expected.empty() || d.ch2dout!=scsp_expected.front()) fail("SCSP read value mismatch");
            scsp_expected.pop_front();
            if(scsp_pending) {scsp_max=std::max(scsp_max,cycle-scsp_start);scsp_pending=false;}
        }
        if(d.scsp_overrun||d.sync_late) fail("SCSP overrun or sync_late");
    }
    void init() {
        for(int i=0;i<8;++i) edge();d.init=0;
        while(!d.ready) {edge();if(cycle>40000) fail("initialization timeout");}
    }
    void traffic(unsigned t, unsigned mode) {
        // Paired swallowed edges, as the GB-209 core-clock contract requires.
        d.core_ce=(mode&8)?((t/2)%37!=0):1;
        d.g2_en=!(mode&4);
        if(t%8192==0) {
            scenario=t/8192;
            unsigned kind=scenario%8;
            d.wr_a=d.wr_b=0;d.rd_a=d.rd_b=(scenario/8)&1;
            unsigned mask=kind==0?0:kind==1?0xf0:kind==2?0x0f:kind==3?((scenario&8)?0x0f:0xf0):kind==4?0xff:kind==5?0xa0:kind==6?0x05:0;
            if((scenario/2)&1) d.wr_b=mask;else d.wr_a=mask;
            d.addr_a0=0x1234;d.addr_b0=0x5678;d.addr_a1=0x2345;d.addr_b1=0x6789;
            d.din_a=0x1234abcd5678ef90ULL;d.din_b=0xdead1234beef5678ULL;
        }
        if(t>1048576 && t%256==0) {
            unsigned r=random();d.wr_a=d.wr_b=0;
            unsigned mask=(r>>8)&255;
            if((r&7)<6) {if(r&8)d.wr_a=mask;else d.wr_b=mask;}
            d.rd_a=(r>>16)&1;d.rd_b=(r>>17)&1;
        }
        // Request remains stable through acceptance; one idle cycle follows ack.
        if(d.g_ack) d.g_req=0;
        else if(!d.g_req && (meas || !before || !(d.wr_a||d.wr_b||d.write_epoch))) {
            // Separate generic randomness from the common VDP2/SCSP stimulus.
            unsigned r=unsigned(t)*0x9e3779b9u+276; r^=r>>16;
            d.g_req=1;d.g_we=(r>>8)&1;
            unsigned b=(r>>9)&1;
            unsigned gv=(r%7==0 && !d.g_we);
            d.g_addr=(gv<<23)|(b<<22)|(gv?0x100:0x20000)|(r&127);
            d.g_wdata=r>>16;d.g_be=1+r%3;
            d.g_long=(!before && !d.g_we && !gv) ? (long_mode==2 ? ((r>>12)&1) : long_mode) : 0;
            if(meas) {d.g_we=0;d.g_addr=0x20000|(r&127);d.g_long=(!before && long_mode==1);}
        }
        // Requests are held for four clocks (longer than a swallowed period).
        // At least 64 clocks separate them, with varied request phase.
        if(t%128==4) {d.ch2rd=0;d.ch2wr=0;}
        if(t%128==64+(scenario%16)*2) {
            unsigned r=random();d.ch2addr=(r&127);d.ch2din=r>>16;
            if(r&1) {d.ch2wr=1+r%3;scsp_writes.push_back({true,d.ch2addr,d.ch2din,d.ch2wr});}
            else {d.ch2rd=1;scsp_start=cycle+1;scsp_pending=true;}
        }
    }
    void run() {
        init();
        for(unsigned t=0;t<2097152;++t) {traffic(t,(t/65536)%16);edge();}
        d.wr_a=d.wr_b=d.rd_a=d.rd_b=d.ch2rd=d.ch2wr=d.g_req=0;d.core_ce=1;
        for(unsigned t=0;t<128;++t) edge();
        if(meas) for(int k=0;k<8;k++) std::printf("MEASURE variant=%s kind=%d reads_per_1000_clocks=%.1f words_per_1000_clocks=%.1f\n",before?"before":"after",k,kind_acks[k]/(16*8192/1000.0),kind_words[k]/(16*8192/1000.0));
        if(long_left || !gen_flags.empty()) fail("a generic read did not finish");
        std::printf("LONG variant=%s long_reads=%llu\n",before?"before":"after",(unsigned long long)long_reads);
        std::printf("RESULT variant=%s cycles=%llu generic_words=%llu generic_acks=%llu writes=%llu scsp_reads=%llu vdp_reads=%llu scsp_max=%llu\n",
            before?"before":"after",(unsigned long long)cycle,(unsigned long long)reads,(unsigned long long)acks,
            (unsigned long long)writes,(unsigned long long)scsp_reads,(unsigned long long)vdp_reads,(unsigned long long)scsp_max);
    }
};
int main(int argc,char **argv) {
    Verilated::commandArgs(argc,argv);
    std::string variant=argc>1?argv[1]:"after", dir=argc>2?argv[2]:"/tmp";
    try {
        Runner r(variant=="before");
        std::string file=dir+"/baseline.txt";
        if(!r.before) {
            std::ifstream f(file); std::string line;
            if(!f) throw std::runtime_error("missing baseline");
            while(std::getline(f,line)) {
                std::istringstream ss(line); char k; ss>>k;
                if(k=='D') {int a,b,c,d;ss>>a>>b>>c>>d;r.reference_adj.insert({a,b,c,d});}
            }
        }
        r.run();
        if(r.before) {
            std::ofstream f(file);
            for(auto [key,val]:r.metrics.min) f<<"M "<<key<<" "<<val<<"\n";
            for(auto [direction,gap,from,to]:r.metrics.adj) f<<"D "<<direction<<" "<<gap<<" "<<from<<" "<<to<<"\n";
            f<<"S "<<r.scsp_max<<"\n";
        } else {
            std::ifstream f(file);std::string line;
            Metrics old;U max=0;
            while(std::getline(f,line)) {
                std::istringstream ss(line);char k;ss>>k;
                if(k=='M') {std::string key;int v;ss>>key>>v;old.min[key]=v;}
                if(k=='D') {int a,b,c,d;ss>>a>>b>>c>>d;old.adj.insert({a,b,c,d});}
                if(k=='S') ss>>max;
            }
            for(auto [key,val]:r.metrics.min) {
                std::printf("TIMING %s old=%d new=%d\n",key.c_str(),old.min.at(key),val);
                if(val<old.min.at(key)) r.fail("new timing minimum below baseline: "+key);
            }
            for(auto x:r.metrics.adj) if(!old.adj.count(x)) {
                auto [direction,gap,from,to]=x;
                std::printf("NOTE new DQ pattern direction=%d gap=%d slots=%d->%d\n",direction,gap,from,to);
                if(gap<=2) r.fail("new DQ adjacency direction="+std::to_string(direction)+" gap="+std::to_string(gap)+" slots="+std::to_string(from)+"->"+std::to_string(to));
            }
            if(r.scsp_max>max) r.fail("SCSP maximum latency increased");
        }
        return 0;
    } catch(const std::exception &e) {std::printf("STOP %s\n",e.what());return 1;}
}

// Host side of DEC TD/SMP (SSU); see vt_ssu.h.

#include <stdio.h>
#include <string.h>

#include "vt_ssu.h"

const ssu_dialect ssu_vt420 = { "vt420", 'A', 2, 'a', 'e', 1, 1, 2500, 3, 0, 'B', 0 };
const ssu_dialect ssu_vt520 = { "vt520", 'A', 4, 'a', 'a', 1, 1, 2000, 3, 1, 'B', 1 };

#define OK '@'

enum { P_DATA, P_ESC, P_CMD };

static uint8_t sid_ch(int sid) { return (uint8_t)('@' + sid); }

std::string ssu_cmd(uint8_t op, const std::string &par)
{
	std::string m;
	m += (char)SSU_DC4;
	m += (char)op;
	m += par;
	m += (char)SSU_FS;
	return m;
}

// 16 bits as [x] y z: x = bits 14:10, y = 9:5 (20h + value), z = 4:0 plus
// bit 15 in its 20h bit (40h + value). x is left out when zero.
std::string ssu_credits(int sid, unsigned n)
{
	std::string p(1, (char)sid_ch(sid));
	unsigned x = (n >> 10) & 0x1F, y = (n >> 5) & 0x1F;
	if (x) p += (char)(0x20 + x);
	p += (char)(0x20 + y);
	p += (char)(0x40 + (n & 0x1F) + (n & 0x8000 ? 0x20 : 0));
	return ssu_cmd(SSU_CREDIT, p);
}

long ssu_credits_decode(const std::string &par)
{
	size_t n = par.size();
	if (n < 2 || n > 4) return -1;
	long v = 0;
	for (size_t i = 1; i + 1 < n; i++)
	{
		uint8_t c = (uint8_t)par[i];
		if (c < 0x20 || c > 0x3F) return -1;
		v = v << 5 | (c & 0x1F);
	}
	uint8_t z = (uint8_t)par[n - 1];
	if (z < 0x40 || z > 0x7F) return -1;
	v = v << 5 | (z & 0x1F);
	if (z & 0x20) v |= 0x8000;
	return v;
}

static void report(ssu *s, uint8_t op, uint8_t param, int ok)
{
	std::string p;
	p += (char)op;
	p += (char)param;
	p += (char)(ok ? OK : s->d->err);
	s->ctrl += ssu_cmd(SSU_REPORT, p);
}

// A command that wants a REPORT; param is what the REPORT names.
static void send_acked(ssu *s, uint8_t op, uint8_t param, const std::string &par, uint64_t now)
{
	std::string m = ssu_cmd(op, par);
	s->ctrl += m;
	if (s->npend == SSU_PENDING)
	{
		// Oldest dropped; it can no longer be retried.
		for (int i = 1; i < SSU_PENDING; i++) s->pend[i - 1] = s->pend[i];
		s->npend--;
	}
	ssu_pending &p = s->pend[s->npend++];
	p.op = op;
	p.param = param;
	p.tries = 0;
	p.t = now;
	p.msg = m;
}

static void unpend(ssu *s, int i)
{
	for (int j = i + 1; j < s->npend; j++) s->pend[j - 1] = s->pend[j];
	s->npend--;
}

static void unpend_sid(ssu *s, int sid)
{
	for (int i = s->npend - 1; i >= 0; i--)
		if (s->pend[i].param == sid_ch(sid) && s->pend[i].op != SSU_REPORT) unpend(s, i);
}

static void flush_rx(ssu *s)
{
	if (s->rxd.empty()) return;
	if (s->ops.data) s->ops.data(s->ops.ctx, s->rx_sel, (const uint8_t *)s->rxd.data(), (int)s->rxd.size());
	s->rxd.clear();
}

static void clear_credits(ssu_session &c)
{
	c.tx_credit = c.rx_granted = 0;
	c.zeroing = c.overrun = c.want = 0;
	c.stall = c.zwin = 0;
	c.txq.clear();
}

static void drop_session(ssu *s, int sid, int err, int notify)
{
	ssu_session &c = s->s[sid];
	if (c.state == SSU_S_CLOSED) return;
	if (sid == s->rx_sel) { flush_rx(s); s->rx_sel = 0; }
	if (sid == s->tx_sel) s->tx_sel = 0;
	c.state = SSU_S_CLOSED;
	c.name[0] = 0;
	clear_credits(c);
	unpend_sid(s, sid);
	if (notify && s->ops.close) s->ops.close(s->ops.ctx, sid, err);
}

static void set_link(ssu *s, int up)
{
	int was = s->link == SSU_L_ON;
	s->link = up ? SSU_L_ON : SSU_L_OFF;
	if (was != up && s->ops.link) s->ops.link(s->ops.ctx, up);
}

static void zero_all(ssu *s)
{
	flush_rx(s);
	for (int i = 1; i <= SSU_MAX; i++) clear_credits(s->s[i]);
	s->rx_sel = s->tx_sel = 0;
	s->restoring = 0;
	s->npend = 0;
	s->ctrl.clear();
	s->xoff = 0;
}

static int live(const ssu *s)
{
	for (int i = 1; i <= SSU_MAX; i++)
		if (s->s[i].state != SSU_S_CLOSED) return 1;
	return 0;
}

static void grant(ssu *s, int sid)
{
	ssu_session &c = s->s[sid];
	if (s->link != SSU_L_ON || c.state != SSU_S_OPEN || c.zeroing) return;
	if (c.rx_granted >= s->topup) return;
	long room = s->ops.space ? s->ops.space(s->ops.ctx, sid) : (long)s->grant_max;
	if (room > (long)s->grant_max) room = s->grant_max;
	if (room <= (long)c.rx_granted) return;
	unsigned n = (unsigned)(room - c.rx_granted);
	if (n > 0xFFFF) n = 0xFFFF;
	c.rx_granted += n;
	s->ctrl += ssu_credits(sid, n);
}

void ssu_init(ssu *s, const ssu_dialect *d, const ssu_ops *ops)
{
	s->d = d;
	if (ops) s->ops = *ops;
	else memset(&s->ops, 0, sizeof s->ops);
	s->link = SSU_L_OFF;
	s->nsess = d->sessions;
	s->rr = 1;
	s->peer_variant = s->peer_max = 0;
	for (int i = 0; i <= SSU_MAX; i++)
	{
		s->s[i].state = SSU_S_CLOSED;
		s->s[i].name[0] = 0;
	}
	s->pst = P_DATA;
	s->par.clear();
	s->par_bad = 0;
	s->rxd.clear();
	zero_all(s);
	s->grant_max = 2048;
	s->topup = 256;
	s->verify_ms = 5000;
	s->chunk = 64;
	s->zero_ms = 300;
	memset(&s->st, 0, sizeof s->st);
}

int ssu_disable(ssu *s)
{
	if (s->link != SSU_L_ON && s->link != SSU_L_ENABLING) return 0;
	for (int i = 1; i <= SSU_MAX; i++) drop_session(s, i, 0, 0);
	zero_all(s);
	s->ctrl = ssu_cmd(SSU_DISABLE, "@@@");
	set_link(s, 0);
	return 1;
}

void ssu_restart(ssu *s)
{
	zero_all(s);
	s->pst = P_DATA;
	set_link(s, 0);
}

static void link_lost(ssu *s)
{
	s->st.lost++;
	zero_all(s);
	set_link(s, 0);
}

static int sid_of(const ssu *s, uint8_t c)
{
	int id = c - '@';
	return id >= 1 && id <= s->nsess ? id : 0;
}

static std::string open_par(const ssu *s, int sid, const char *name)
{
	std::string p(1, (char)sid_ch(sid));
	if ((name && *name) || s->d->empty_us)
	{
		p += (char)SSU_US;
		p += name ? name : "";
		p += (char)SSU_US;
	}
	else p += '@';
	return p;
}

static void restore(ssu *s, uint64_t now)
{
	send_acked(s, SSU_RESTORE, s->d->all, "", now);
	for (int i = 1; i <= s->nsess; i++)
		if (s->s[i].state != SSU_S_CLOSED)
		{
			clear_credits(s->s[i]);
			s->s[i].state = SSU_S_OPENING;
			send_acked(s, SSU_OPEN, sid_ch(i), open_par(s, i, s->s[i].name), now);
		}
	send_acked(s, SSU_RESTORE_END, s->d->all, "", now);
}

static void on_probe(ssu *s, const std::string &p, uint64_t now)
{
	if (p.size() < 3) { s->st.bad++; return; }
	int state = p[0] - '@';
	s->peer_variant = (uint8_t)p[1];
	s->peer_max = (uint8_t)(p[2] - '@');
	int n = s->peer_max < s->d->sessions ? s->peer_max : s->d->sessions;
	if (n < 1) n = 1;
	if (n > SSU_MAX) n = SSU_MAX;
	if (state == 0)
	{
		// Terminal (re)starts SSU; anything it held is gone.
		zero_all(s);
		s->nsess = n;
		for (int i = n + 1; i <= SSU_MAX; i++) drop_session(s, i, 1, 1);
		set_link(s, 0);
		s->link = SSU_L_ENABLING;
		std::string r;
		r += (char)(live(s) ? 'B' : 'A');
		r += (char)s->d->variant;
		r += (char)('@' + n);
		send_acked(s, SSU_PROBE, s->d->all, r, now);
		return;
	}
	// Answer to our probe: terminal enabled, with sessions if state 2. A
	// terminal without sessions (RIS, power-up) has forgotten ours.
	s->nsess = n;
	if (state != 2)
		for (int i = 1; i <= SSU_MAX; i++) drop_session(s, i, 1, 1);
	report(s, SSU_PROBE, s->d->all, 1);
	for (int i = s->npend - 1; i >= 0; i--)
		if (s->pend[i].op == SSU_PROBE) unpend(s, i);
	set_link(s, 1);
	if (state == 2)
	{
		s->restoring = 1;
		send_acked(s, SSU_RESTORE_REQ, s->d->all, "", now);
	}
}

static void on_open(ssu *s, const std::string &p, uint64_t now)
{
	(void)now;
	int sid = p.empty() ? 0 : sid_of(s, p[0]);
	if (!sid)
	{
		if (!p.empty()) report(s, SSU_OPEN, p[0], 0);
		s->st.bad++;
		return;
	}
	char name[SSU_NAME + 1] = "";
	if (p.size() > 1 && p[1] == SSU_US)
	{
		size_t e = p.find((char)SSU_US, 2);
		std::string n = p.substr(2, e == std::string::npos ? std::string::npos : e - 2);
		snprintf(name, sizeof name, "%s", n.c_str());
	}
	ssu_session &c = s->s[sid];
	if (c.state == SSU_S_CLOSED)
	{
		if (s->ops.open && !s->ops.open(s->ops.ctx, sid, name))
		{
			report(s, SSU_OPEN, sid_ch(sid), 0);
			return;
		}
		snprintf(c.name, sizeof c.name, "%s", name);
	}
	// Reopen of a live session (lost REPORT, or restore by the terminal)
	// keeps it and starts its credits over.
	unpend_sid(s, sid);
	clear_credits(c);
	c.state = SSU_S_OPEN;
	c.restored = 1;
	if (s->d->open_selects && !s->rx_sel) s->rx_sel = sid;
	report(s, SSU_OPEN, sid_ch(sid), 1);
	grant(s, sid);
}

static void on_report(ssu *s, const std::string &p, uint64_t now)
{
	if (p.size() < 3) { s->st.bad++; return; }
	uint8_t op = p[0], param = p[1];
	int ok = (uint8_t)p[2] == OK;
	int hit = -1;
	for (int i = 0; i < s->npend && hit < 0; i++)
		if (s->pend[i].op == op && s->pend[i].param == param) hit = i;
	for (int i = 0; i < s->npend && hit < 0; i++)
		if (s->pend[i].op == op) hit = i;
	if (hit < 0) return;
	uint8_t pp = s->pend[hit].param;
	unpend(s, hit);
	int sid = sid_of(s, pp);
	switch (op)
	{
	case SSU_PROBE:
		if (ok) set_link(s, 1);
		else link_lost(s);
		break;
	case SSU_OPEN:
		if (!sid) break;
		if (ok)
		{
			s->s[sid].state = SSU_S_OPEN;
			grant(s, sid);
		}
		else drop_session(s, sid, 1, 1);
		break;
	case SSU_ZERO:
		if (sid)
		{
			s->s[sid].zeroing = 0;
			s->s[sid].rx_granted = 0;
			s->s[sid].overrun = 0;
			grant(s, sid);
		}
		break;
	case SSU_RESTORE_END:
		s->restoring = 0;
		break;
	}
	(void)now;
}

static void send_zero(ssu *s, int sid, uint64_t now)
{
	ssu_session &c = s->s[sid];
	if (c.zeroing) return;
	c.zeroing = 1;
	send_acked(s, SSU_ZERO, sid_ch(sid), std::string(1, (char)sid_ch(sid)), now);
}

static void reset_session(ssu *s, int sid)
{
	ssu_session &c = s->s[sid];
	if (c.state != SSU_S_OPEN) return;
	if (sid == s->rx_sel) flush_rx(s);
	clear_credits(c);
	unpend_sid(s, sid);
	if (sid == s->tx_sel) s->tx_sel = 0;
	if (s->ops.reset) s->ops.reset(s->ops.ctx, sid);
}

static void command(ssu *s, uint64_t now)
{
	flush_rx(s);
	const std::string &p = s->par;
	uint8_t op = s->op;
	if (s->par_bad) { s->st.bad++; return; }
	int sid = p.empty() ? 0 : sid_of(s, p[0]);
	int open = sid && s->s[sid].state == SSU_S_OPEN;
	switch (op)
	{
	case SSU_PROBE: on_probe(s, p, now); return;
	case SSU_OPEN: on_open(s, p, now); return;
	case SSU_REPORT: on_report(s, p, now); return;
	case SSU_RESTORE_REQ:
		report(s, op, s->d->all, 1);
		restore(s, now);
		return;
	case SSU_RESTORE:
		// The terminal reopens what it holds; the rest is gone at '>'.
		s->restoring = 1;
		for (int i = 1; i <= SSU_MAX; i++) s->s[i].restored = 0;
		report(s, op, s->d->all, 1);
		return;
	case SSU_RESTORE_END:
		if (s->restoring)
			for (int i = 1; i <= SSU_MAX; i++)
				if (!s->s[i].restored) drop_session(s, i, 1, 1);
		s->restoring = 0;
		report(s, op, s->d->all, 1);
		return;
	case SSU_DISABLE:
		report(s, op, s->d->all, 1);
		flush_rx(s);
		for (int i = 1; i <= SSU_MAX; i++) drop_session(s, i, 0, 1);
		{
			std::string keep = s->ctrl;
			zero_all(s);
			s->ctrl = keep;
		}
		set_link(s, 0);
		return;
	}
	if (!strchr("#*+-.0:?", op))
	{
		s->st.unknown++;
		return;
	}
	if (p.empty()) { s->st.bad++; return; }
	switch (op)
	{
	case SSU_SELECT:
		if (open) s->rx_sel = sid;
		report(s, op, p[0], open);
		if (open) grant(s, sid);
		break;
	case SSU_RESET:
		if (p[0] == '@')
			for (int i = 1; i <= SSU_MAX; i++) reset_session(s, i);
		else if (open) reset_session(s, sid);
		report(s, op, p[0], open || p[0] == '@');
		for (int i = 1; i <= SSU_MAX; i++) grant(s, i);
		break;
	case SSU_CREDIT:
	{
		long n = ssu_credits_decode(p);
		if (n < 0 || !open) { s->st.bad++; break; }
		ssu_session &c = s->s[sid];
		// After its ZERO the terminal grants once at once and again on our
		// REPORT, the second replacing the first.
		if (c.zwin) c.tx_credit = (uint32_t)n;
		else c.tx_credit += (uint32_t)n;
		if (c.tx_credit > 0x10000) c.tx_credit = 0x10000;
		c.stall = 0;
		c.want = 0;
		break;
	}
	case SSU_VERIFY:
		report(s, op, p[0], open);
		if (!open) break;
		if (s->d->verify_zero)
		{
			s->s[sid].zeroing = 0;
			send_zero(s, sid, now);
		}
		else
		{
			s->s[sid].rx_granted = 0;
			grant(s, sid);
		}
		break;
	case SSU_CLOSE:
		report(s, op, p[0], 1);
		drop_session(s, sid, p.size() > 1 && p[1] != OK, 1);
		break;
	case SSU_ZERO:
		if (open)
		{
			s->s[sid].tx_credit = 0;
			s->s[sid].stall = 0;
			s->s[sid].zwin = now + s->zero_ms;
		}
		report(s, op, p[0], open);
		break;
	case SSU_BREAK:
		if (open && s->ops.brk) s->ops.brk(s->ops.ctx, sid);
		break;
	case SSU_QUERY:
		report(s, op, p[0], open);
		break;
	}
}

static void data_byte(ssu *s, uint8_t b)
{
	int sid = s->rx_sel;
	if (!sid || s->s[sid].state != SSU_S_OPEN) { s->st.dropped++; return; }
	ssu_session &c = s->s[sid];
	if (c.rx_granted) c.rx_granted--;
	else
	{
		s->st.overrun++;
		c.overrun++;
	}
	s->rxd += (char)b;
}

void ssu_input(ssu *s, const uint8_t *d, int n, uint64_t now)
{
	int stray = 0;
	for (int i = 0; i < n; i++)
	{
		uint8_t b = d[i];
		if (b == SSU_DC1 || b == SSU_DC3)
		{
			// XON while running: the terminal has restarted (RIS ends with one).
			if (b == SSU_DC1 && !s->xoff && s->link == SSU_L_ON) stray = 1;
			s->xoff = b == SSU_DC3;
			continue;
		}
		switch (s->pst)
		{
		case P_DATA:
			if (b == SSU_DC4) s->pst = P_ESC;
			else data_byte(s, b);
			break;
		case P_ESC:
			s->pst = P_DATA;
			if (b == 'Q') data_byte(s, SSU_DC1);
			else if (b == 'S') data_byte(s, SSU_DC3);
			else if (b == 'T') data_byte(s, SSU_DC4);
			else if (b >= '!' && b <= '?')
			{
				s->pst = P_CMD;
				s->op = b;
				s->par.clear();
				s->par_bad = 0;
			}
			else if (b == SSU_DC4)
			{
				s->st.bad++;
				s->pst = P_ESC;
			}
			else
			{
				// Not ours: both bytes are session data.
				s->st.bad++;
				data_byte(s, SSU_DC4);
				data_byte(s, b);
			}
			break;
		case P_CMD:
			if (b == SSU_FS)
			{
				s->pst = P_DATA;
				command(s, now);
			}
			else if (b == SSU_DC4)
			{
				s->st.bad++;
				s->pst = P_ESC;
			}
			else if (s->par.size() < 64) s->par += (char)b;
			else s->par_bad = 1;
			break;
		}
	}
	flush_rx(s);
	if (stray && s->d->host_probe && !s->xoff)
	{
		s->st.reprobe++;
		ssu_probe(s, now);
		return;
	}
	for (int i = 1; i <= SSU_MAX; i++)
	{
		ssu_session &c = s->s[i];
		if (c.overrun && c.state == SSU_S_OPEN && s->link == SSU_L_ON) send_zero(s, i, now);
	}
}

void ssu_poll(ssu *s, uint64_t now)
{
	for (int i = 0; i < s->npend; i++)
	{
		ssu_pending &p = s->pend[i];
		if (now - p.t < s->d->retry_ms) continue;
		if (!s->ctrl.empty() || s->xoff)
		{
			// Still queued or held by XOFF: the terminal has not had it.
			p.t = now;
			continue;
		}
		if (p.tries >= s->d->retries)
		{
			link_lost(s);
			return;
		}
		p.tries++;
		p.t = now;
		s->st.retries++;
		s->ctrl += p.msg;
	}
	if (s->link != SSU_L_ON) return;
	for (int i = 1; i <= s->nsess; i++)
	{
		ssu_session &c = s->s[i];
		if (c.state != SSU_S_OPEN) continue;
		if (c.zwin && now >= c.zwin) c.zwin = 0;
		grant(s, i);
		if (!(c.want && !c.tx_credit) && c.txq.size() <= c.tx_credit) { c.stall = 0; continue; }
		if (!c.stall) c.stall = now ? now : 1;
		else if (now - c.stall >= s->verify_ms)
		{
			int waiting = 0;
			for (int j = 0; j < s->npend; j++)
				if (s->pend[j].op == SSU_VERIFY && s->pend[j].param == sid_ch(i)) waiting = 1;
			if (!waiting)
				send_acked(s, SSU_VERIFY, sid_ch(i), std::string(1, (char)sid_ch(i)), now);
			c.stall = now;
		}
	}
}

int ssu_room(const ssu *s, int sid)
{
	if (sid < 1 || sid > s->nsess || s->link != SSU_L_ON) return 0;
	const ssu_session &c = s->s[sid];
	if (c.state != SSU_S_OPEN || c.zwin || c.txq.size() >= c.tx_credit) return 0;
	return (int)(c.tx_credit - c.txq.size());
}

int ssu_write(ssu *s, int sid, const uint8_t *d, int n)
{
	int r = ssu_room(s, sid);
	if (n > r)
	{
		n = r;
		if (sid >= 1 && sid <= SSU_MAX) s->s[sid].want = 1;
	}
	if (n > 0) s->s[sid].txq.append((const char *)d, n);
	return n > 0 ? n : 0;
}

static int escaped(uint8_t b) { return b == SSU_DC1 || b == SSU_DC3 || b == SSU_DC4; }

int ssu_output(ssu *s, uint8_t *buf, int max)
{
	if (s->xoff) return 0;
	int o = 0;
	int n = (int)s->ctrl.size() < max ? (int)s->ctrl.size() : max;
	memcpy(buf, s->ctrl.data(), n);
	s->ctrl.erase(0, n);
	o = n;
	if (!s->ctrl.empty() || s->link != SSU_L_ON) return o;
	if (s->rr < 1 || s->rr > s->nsess) s->rr = 1;
	for (int idle = 0; o < max && idle < s->nsess; s->rr = s->rr % s->nsess + 1)
	{
		int sid = s->rr;
		ssu_session &c = s->s[sid];
		unsigned can = c.state == SSU_S_OPEN && !c.zwin ? (unsigned)c.txq.size() : 0;
		if (can > c.tx_credit) can = c.tx_credit;
		if (can > s->chunk) can = s->chunk;
		if (!can) { idle++; continue; }
		idle = 0;
		if (s->tx_sel != sid)
		{
			if (max - o < 5) break;
			std::string sel = ssu_cmd(SSU_SELECT, std::string(1, (char)sid_ch(sid)));
			memcpy(buf + o, sel.data(), sel.size());
			o += (int)sel.size();
			s->tx_sel = sid;
		}
		unsigned k = 0;
		for (; k < can; k++)
		{
			uint8_t b = (uint8_t)c.txq[k];
			if (escaped(b))
			{
				if (max - o < 2) break;
				buf[o++] = SSU_DC4;
				buf[o++] = b == SSU_DC1 ? 'Q' : b == SSU_DC3 ? 'S' : 'T';
			}
			else
			{
				if (o == max) break;
				buf[o++] = b;
			}
		}
		c.txq.erase(0, k);
		c.tx_credit -= k;
		// Buffer full mid-chunk: this session goes on next call.
		if (k < can) break;
	}
	return o;
}

int ssu_open(ssu *s, int sid, const char *name, uint64_t now)
{
	for (int i = 1; !sid && i <= s->nsess; i++)
		if (s->s[i].state == SSU_S_CLOSED) sid = i;
	if (sid < 1 || sid > s->nsess || s->link != SSU_L_ON) return 0;
	ssu_session &c = s->s[sid];
	if (c.state != SSU_S_CLOSED) return 0;
	clear_credits(c);
	snprintf(c.name, sizeof c.name, "%s", name ? name : "");
	c.state = SSU_S_OPENING;
	send_acked(s, SSU_OPEN, sid_ch(sid), open_par(s, sid, c.name), now);
	return sid;
}

void ssu_close(ssu *s, int sid, int err, uint64_t now)
{
	if (sid < 1 || sid > SSU_MAX || s->s[sid].state == SSU_S_CLOSED) return;
	drop_session(s, sid, err, 0);
	if (s->link != SSU_L_ON) return;
	std::string p(1, (char)sid_ch(sid));
	p += (char)(err ? s->d->err : OK);
	send_acked(s, SSU_CLOSE, sid_ch(sid), p, now);
}

void ssu_probe(ssu *s, uint64_t now)
{
	zero_all(s);
	set_link(s, 0);
	s->link = SSU_L_PROBING;
	std::string p = "@";
	p += (char)s->d->variant;
	p += (char)s->d->probe_max;
	send_acked(s, SSU_PROBE, s->d->all, p, now);
}

int ssu_pending_out(const ssu *s)
{
	size_t n = s->ctrl.size();
	if (s->link == SSU_L_ON)
		for (int i = 1; i <= s->nsess; i++)
		{
			const ssu_session &c = s->s[i];
			if (c.state == SSU_S_OPEN && !c.zwin)
				n += c.txq.size() < c.tx_credit ? c.txq.size() : c.tx_credit;
		}
	return (int)n;
}

int ssu_is_open(const ssu *s, int sid)
{
	return sid >= 1 && sid <= SSU_MAX && s->s[sid].state == SSU_S_OPEN;
}

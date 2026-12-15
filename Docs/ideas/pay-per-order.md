# Idea: pay per order, workers choose their work

*Owner's idea, written down 2026-12-14. Not planned, not built.*

## The problem

Factory owners are short of labour. Zepto, Blinkit and the food delivery
platforms are taking their workers.

## The idea

1. The owner first uses this software to see, for a month, how much business
   they do and how much they pay in wages.
2. With that overview in hand, we suggest a pay-as-you-go model to them.
3. Workers choose their own work.
4. They can work overtime if they wish, to finish the portion they took.
5. They are paid per order.

Why it could work: it is more feasible for both sides than a fixed wage, and it
gives workers the choice that the delivery platforms give them.

## In the owner's words

> These guys are having a labor epidemic due to Zepto, Blinkit, all these food
> delivery platforms. So what I'll be suggesting these owners is that once they
> have a look over the kind of business they do in a month and the kind of wages
> they pay to their workforce, once they have an overview of that with this
> managing software, they can introduce a pay as you go model where workers can
> choose their work. They can also work overtime if they wish, just to complete
> that portion and get their pay per order, which is more feasible.

---

## Notes added by Claude (not the owner's)

**What it would stand on**

- Machine scanning (planned in `Docs/architecture/19-linesight-workspaces.md`):
  it would say who worked on which order, on which machine, from when to when.
  Pay per order needs that record.
- Pieces made are counted per machine today, not per worker.

**To decide when we pick it up**

- Is the pay set per order, per piece or per stage, and who sets it?
- How is it split when several workers share one order?
- Who pays for scrap and rework?
- Is there a minimum a worker gets in a slow month?
- Minimum wage, overtime, PF and ESI rules: check with an accountant or labour
  lawyer before suggesting this to a client.

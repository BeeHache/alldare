# Dedicated E-Commerce Microservice (`harborline-commerce`) — Design Document

> **Document Status:** Master Architecture & Technical Design Document  
> **Target Service:** `harborline-commerce`  
> **Cross-References:** `docs/business/monetization_design.md` (Revenue Splits), `docs/infrastructure/deployment_design.md` (Container Mesh)  

---

## 1. Executive Summary & Module Overview

The **`harborline-commerce`** microservice provides an integrated, creator-first social e-commerce engine for the Harborline Platform. It enables content creators, musicians, and brands to sell merchandise, digital downloads, and custom services directly to their audience inside Angular Web (`harborline-web`) and Kotlin Multiplatform Mobile (`harborline-mobile`) feeds.

To accommodate both established brands and new creators, `harborline-commerce` implements a **Dual E-Commerce Operating Model**:
- **Model A (External Store Synchronization):** Live catalog sync and automated order routing for creators with existing Shopify or WooCommerce stores.
- **Model B (Native Headless Storefront):** Out-of-the-box self-hosted headless commerce engine (**MedusaJS** or **Shopizer Java Spring Boot**) for creators without an existing store.

```mermaid
flowchart TD
    Creator["Creator Onboarding"] --> StrategyChoice{"Does Creator Have an Existing Store?"}

    subgraph "Model A: External Store Synchronization & Order Routing"
        StrategyChoice -->|"Existing Store"| ExtStore["External Store (Shopify / WooCommerce / Gumroad)"]
        ExtStore --> SyncCatalog["1. Sync Products & Live Inventory via Webhooks"]
        SyncCatalog --> InAppPurchaseA["2. Customer Buys in Harborline Feed"]
        InAppPurchaseA --> RouteOrder["3. Route Order API to External Store for Fulfillment"]
    end

    subgraph "Model B: Native Platform Storefront (MedusaJS / Shopizer)"
        StrategyChoice -->|"No Existing Store"| NativeStore["Native Storefront (MedusaJS Node.js OR Shopizer Spring Boot)"]
        NativeStore --> DigitalDeliv["Digital File Downloads (via harborline-media)"]
        NativeStore --> PrintMerch["On-Demand Merch Fulfillment (Printful / Gelato APIs)"]
        DigitalDeliv & PrintMerch --> InAppPurchaseB["Customer Buys in Harborline Feed"]
    end

    InAppPurchaseA & InAppPurchaseB --> FinancialStream["Emit Redis Event: stream:commerce:orders"]
    FinancialStream --> FIN["harborline-financial Microservice<br/>(Calculates 95% Creator / 5% Platform Split)"]
```

---

## 2. Dual E-Commerce Operating Model Specifications

### 2.1 Model A: External Store Synchronization & Automated Order Routing

For established creators with existing e-commerce infrastructure (Shopify, WooCommerce, BigCommerce, Gumroad):

1. **Catalog & Inventory Sync:** `harborline-commerce` subscribes to external store webhooks (`product.updated`, `inventory.level_changed`) to maintain real-time inventory levels, variant pricing, and price parity on Harborline.
2. **Automated Order Routing:** When a customer completes checkout on Harborline, `harborline-commerce` invokes the creator's external API (`POST /admin/api/orders.json` on Shopify) to place the order directly into the creator's existing store dashboard. Their existing warehouse and fulfillment team ships the product without altering their operational workflow.
3. **Live Stock Verification:** Before displaying an interactive "Buy Now" card on in-feed posts, `harborline-commerce` performs a lightweight live stock check to prevent overselling out-of-stock items.

---

### 2.2 Model B: Native Platform Storefront (Powered by MedusaJS or Shopizer)

For creators without an existing online store, `harborline-commerce` provides a containerized, self-hosted headless e-commerce instance:

1. **Digital Downloads:** Instant automated download delivery of ebooks, video courses, LUTs, and audio presets (stored securely in `harborline-media` S3 storage with temporary pre-signed download tokens).
2. **On-Demand Merch Fulfillment:** Direct API integration with print-on-demand services (Printful, Gelato) so t-shirts, hoodies, and stickers are printed and shipped automatically upon purchase.
3. **Services & Bookings:** 1-on-1 consultations and custom video shoutout requests.

---

## 3. Off-the-Shelf FLOSS & Java-Based Headless E-Commerce Evaluation

### 3.1 Non-Java FLOSS Alternatives

| Solution | Tech Stack & Architecture | License | Strategic Evaluation for Harborline |
| :--- | :--- | :--- | :--- |
| **MedusaJS (Top Choice Node.js)** ⭐ | **Node.js / TypeScript + PostgreSQL + Redis.** 100% Headless REST API. | MIT License (100% FLOSS) | **Top Choice for Model B (Node.js).** Native multi-tenant creator support, digital file delivery, automated Stripe webhooks, and Redis event stream integration (`stream:commerce:orders`). |
| **Saleor E-Commerce** | **Python / Django + PostgreSQL + GraphQL API.** High-performance engine. | BSD-3 License (100% FLOSS) | **Top Alternative (Python).** Ultra-fast GraphQL API natively suited for Angular Web UI (`harborline-web`) and KMP Mobile (`harborline-mobile`). |
| **Sylius** | **PHP 8.2+ / Symfony + MySQL / PostgreSQL.** Headless & modular architecture. | MIT License (100% FLOSS) | Flexible PHP framework; good REST API, but requires separate PHP runtime environment. |
| **Bagisto** | **PHP 8.2+ / Laravel + MySQL.** Multi-vendor marketplace engine. | MIT License (100% FLOSS) | Strong multi-vendor support out of the box; Laravel-based REST API. |

---

### 3.2 Java-Based Open-Source Alternatives (Spring Boot Ecosystem)

If Harborline chooses to align `harborline-commerce` 100% with the platform's core **Java 25 / Spring Boot 4.x microservice stack**, the following Java-native engines can be embedded directly:

| Java Solution | Tech Stack & Architecture | License | Strategic Evaluation for Harborline |
| :--- | :--- | :--- | :--- |
| **Shopizer (Top Java Choice)** ⭐ | **Java 17+ / Spring Boot + Spring Security + REST APIs + PostgreSQL.** | MIT License (100% FLOSS) | **Top Java Choice.** Built natively on Spring Boot and REST APIs. Integrates 1-to-1 into Harborline's `harborline-parent-stateful` POM and Spring Cloud microservices mesh without running a separate Node.js container! |
| **Broadleaf Commerce (Community)** | **Java / Spring Boot + Hibernate + PostgreSQL.** Enterprise modular framework. | Apache 2.0 / Commercial | Powerful enterprise Java framework; heavy footprint; advanced features require commercial licensing. |
| **Apache OFBiz** | **Java + Apache Derby / PostgreSQL.** Enterprise ERP and e-commerce suite. | Apache 2.0 (ASF FLOSS) | Extremely mature enterprise suite from Apache Foundation; XML configuration; less aligned with modern REST microservices. |

---

### 3.3 Shopizer Headless REST API Architecture

**Shopizer is natively headless out of the box.** Its core engine (`sm-shop` / `shopizer-rest`) is decoupled into a set of pure, high-performance RESTful JSON APIs:

```mermaid
flowchart TD
    Clients["Harborline Clients"] --> WebUI["Angular 19+ Web UI (harborline-web)"]
    Clients --> MobileApp["Kotlin Multiplatform Mobile (harborline-mobile)"]

    WebUI & MobileApp -->|REST JSON API over HTTPS| ShopizerHeadless["harborline-commerce Microservice<br/>(Shopizer Engine / Spring Boot 4.x)"]

    subgraph "Shopizer Headless REST APIs (/api/v1/)"
        ShopizerHeadless --> CatalogAPI["/api/v1/products (Catalog & Search)"]
        ShopizerHeadless --> CartAPI["/api/v1/cart (Shopping Cart State)"]
        ShopizerHeadless --> CheckoutAPI["/api/v1/checkout (Stripe Payment Integration)"]
        ShopizerHeadless --> AdminAPI["/api/v1/private/merchant (Creator Dashboard)"]
    end

    ShopizerHeadless --> RedisEvent["Publish Event to stream:commerce:orders"]
    RedisEvent --> FinancialService["harborline-financial (Spring Boot 4.x)<br/>Calculates 95% Creator / 5% Platform Split"]
```

---

## 4. In-Content Creator Advertising & Product Tagging

Creators can incorporate self-promotions, sponsored products, and merchandise tags directly into their content:

1. **Interactive Post Product Cards:** Creators attach product stickers/tags to their posts. An interactive **"Shop Product"** or **"View Sponsor"** card renders directly below the post media.
2. **Organic In-Video Promotion:** Creators can promote their products or sponsors inside their videos.
3. **Direct Profile Storefront Tab:** A dedicated **"Shop"** tab appears on the creator's profile (`harborline-profiles`), showcasing their full product catalog.

---

## 5. Event-Driven Financial Integration (`stream:commerce:orders`)

When an order is completed (via either Model A or Model B), `harborline-commerce` emits a Redis Stream event to `stream:commerce:orders`:

```
XADD stream:commerce:orders *
    order_id            <uuid>
    creator_account_id  <uuid>
    customer_profile_id <uuid>
    product_id          <uuid>
    fulfillment_mode    "external_shopify"   # external_shopify | native_digital | native_pod
    gross_amount        49.99
    currency            "USD"
    payment_processor   "stripe"
    transaction_ref     "ch_3M0000000000000000"
    completed_at        "2026-07-31T09:17:41Z"
```

### Consumer Worker (`harborline-financial`):
Upon receiving `stream:commerce:orders`, `harborline-financial`:
1. Calculates the **95% Creator Share** ($47.49) and **5% Platform Transaction Fee** ($2.50).
2. Updates `creator_accounts.accumulated_balance` in PostgreSQL.
3. Schedules automatic payout disbursement via Stripe Connect Express.

---

## 6. Datastore Relational Schemas

### 6.1 `harborline-commerce` PostgreSQL Tables

```sql
-- Database Schema for harborline-commerce
CREATE TABLE commerce_products (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    creator_profile_id      UUID NOT NULL,                 -- ref to harborline-profiles
    title                   VARCHAR(255) NOT NULL,
    description             TEXT,
    price                   NUMERIC(10,2) NOT NULL,
    currency                VARCHAR(3) NOT NULL DEFAULT 'USD',
    product_type            VARCHAR(30) NOT NULL DEFAULT 'digital'
                            CHECK (product_type IN ('digital','physical','service','external')),
    external_url            VARCHAR(500),                  -- e.g. Shopify/Gumroad link
    digital_asset_id        UUID,                          -- Digital file download (ref to harborline-media)
    status                  VARCHAR(20) NOT NULL DEFAULT 'active'
                            CHECK (status IN ('active','archived','out_of_stock')),
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Database Schema for harborline-financial (Commerce Ledger Events)
CREATE TABLE commerce_order_ledgers (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    order_id                UUID NOT NULL UNIQUE,          -- ref to harborline-commerce order
    creator_account_id      UUID NOT NULL REFERENCES creator_accounts(id),
    gross_amount            NUMERIC(12,4) NOT NULL,
    creator_share           NUMERIC(12,4) NOT NULL,        -- 95% of gross_amount
    platform_fee            NUMERIC(12,4) NOT NULL,        -- 5% of gross_amount
    stripe_charge_id        VARCHAR(100),
    status                  VARCHAR(20) NOT NULL DEFAULT 'settled'
                            CHECK (status IN ('settled','pending','refunded')),
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_products_creator ON commerce_products(creator_profile_id, status);
CREATE INDEX idx_commerce_ledger_creator ON commerce_order_ledgers(creator_account_id, status);
```

---

### 6.2 Datastore Schema Comparison: MedusaJS vs. Shopizer PostgreSQL Databases

| Storage Category | MedusaJS Table Schema | Shopizer Table Schema | Data Fields Preserved in Database |
| :--- | :--- | :--- | :--- |
| **Merchant Store Profiles** | Embedded in `store` & `user` tables. | `MERCHANT_STORE` table. | Store code, currency (`USD`), store name, merchant owner user ID, contact email. |
| **Product Catalogs & Variants** | `product`, `product_variant`, `product_category`. | `PRODUCT`, `PRODUCT_DESCRIPTION`, `PRODUCT_VARIANT`. | SKUs, titles, localized descriptions, stock quantities, dimensions, price matrices, media URLs (`harborline-media` S3 links). |
| **Digital Goods & Downloads** | `attachment`, `product_variant` (digital flag). | `DIGITAL_PRODUCT`, `PRODUCT_DIGITAL`. | Asset keys for digital downloads (ebooks, presets, audio stems) delivered via pre-signed S3 URLs. |
| **Shopping Cart Sessions** | `cart`, `line_item`, `shipping_method`. | `SHOPPING_CART`, `SHOPPING_CART_ITEM`. | Session UUIDs, active line items, applied promo codes, selected shipping rates. |
| **Orders & Fulfillment Data** | `order`, `line_item`, `fulfillment`, `tracking_link`. | `ORDERS`, `ORDER_PRODUCT`, `ORDER_STATUS_HISTORY`. | Order UUID, buyer profile ID, purchased SKUs, total price, tax amount, shipping address, fulfillment status, and tracking numbers (Printful/Gelato API). |
| **Payment Transactions** | `payment`, `payment_session`, `refund`. | `ORDER_ACCOUNT`, `ORDER_TOTAL`. | Payment processor type (`stripe`), Stripe Charge IDs, and transaction status logs. *(Zero credit card numbers stored).* |

---

## 7. Security, PCI Compliance & Payment Vaulting

1. **Zero PCI Footprint:** Harborline's servers (`harborline-commerce`, `harborline-financial`) store **0 bytes of raw credit card numbers, CVVs, or expiration dates**. 
2. **Stripe Tokenization:** Credit card entry and Apple Pay/Google Pay checkout are handled on Stripe's PCI-DSS Level 1 infrastructure. Stripe returns opaque Customer (`cus_xxx`) and PaymentMethod (`pm_xxx`) tokens.
3. **1-Click Checkout UX:** Stored tokens enable instant 1-click in-feed purchases without requiring customers to re-enter card details.
